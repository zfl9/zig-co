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

### 纯尾 `zcall` 的站点内联（隐式判定）

**现状：** 未实现。判定档在 `docs/discussions/2026-12-08-zcall-tail-inline.md`（读数、等价性论证、
实现清单与踩坑）。内联点只能是 **Sema**：pass 只消费 AIR，看不到标记也不需要理解它；而且 callee
的未-lowering AIR 在 pass 里不存在——`CallSite.decode` 必须先 `ensureFuncBodyUpToDate(callee)` 取
帧类型才能定 child 槽，那一步已经把 callee 的 body 就地 lowering 成状态机。

**裁定（用户裁定，2026-12-08）：** 判据放在 `zcall` 站点，由编译器**隐式、确定性**执行；不加
关键字、不加内置函数，也不在注册处标记（否决理由见 `closed-issues.md` 的「在声明处标记 zfn 内联」
条）。内联 = 把该站点 callee 的 body 并入 caller、消掉那条 `z_call`。

**判据：** ① caller body 的**挂起类** z 元素（`zcall`、`zfor`、`@yield`）只有一条源码 `zcall`，无 `zfor`、无
`@yield`（`zfor` 的隐式 `zcall` 站点也属挂起类：它的站点不是最终 `ret` 的操作数）；② 该站点是 body 最终
`ret` 的操作数；③ **站点处**的 live plain defer 与 live errdefer 均为空（按作用域链判，不是整函数扫描）；
④ callee 是 comptime 已知的直接调用（**形状不限**：leaf、compositor，站点数不限）；⑤ callee 的 UserRet 与
caller 的返回类型 `.eql`（Sema 侧判）。

①②③④ 是源码形状；③ 的两半性质不同：plain 的 live 为空等价于“该站点本来就在 `cancel_guard_elided` 里”
（cleanup child ⇔ clone 非空），errdefer 的 live 为空是**语义必需**（有 live errdefer 时 continuation 带
`is_non_err` 分支 ⇒ 今天 guard 保留 ⇒ 今天取消不跑 errdefer，内联后会在返回 error 值时跑）。⑤ 是类型
同一性，不可省——只要 `return` 处会插一条 coercion（典型是错误集变宽，`error{OOM}!T` → `anyerror!T`），
`ret` 的操作数就不是站点，`callTailShape` 落不到 `.direct_return`，那类站点今天带 guard。站点之前的
同步代码不受限制——实参与上下文预处理正是这类 body 的用途。前缀里可以有 `@spawn`／`@resume`／`@cancel`／
`@task` 这些同步驱动原语（不产生挂起点，`@task` 只是当前隐藏 task 指针参数的占位），红线只有不能再有
第二个挂起点。

**callee 形状不限的原因：** 站点是被**替换**掉的，不是与 callee 并存，所以合并体的挂起类 z 元素集合就是
callee 的全部挂起类 z 元素（前缀的 `@spawn`／`@resume`／`@cancel`／`@task` 是同步驱动原语，照常留在
合并体里），而 callee 自己已通过 §1.1 的分类约束 ⇒ 不可能出现混用；**caller 的类变成 callee 的类**
（leaf⇒leaf、compositor⇒compositor）。内联对 callee 透明：callee 的 body、帧类型与调用约定都不变，改写
的是 caller 的 body；callee 自己的 lowered body 照旧发布，仍可作 `@spawn` 目标或被别的站点调用。两条工程
注意：内联站点的 `recordZCallEdge` 必须保留（它使记录图成为帧嵌入图的超集，环检测与自递归尾 wrapper 的
“recursive zfn” 诊断无需新逻辑）；`z_tail_zcall` 要跟着**当前正在分析的 body** 保存/恢复（inline 期间
`sema.func_index`/`sema.code` 已是 callee 的），链式纯尾体因此会自然内联到不动点。判定按分析根独立进行：
同一个 zfn 作为别的根时重新判定，结论只由源码形状与类型同一性决定。

**等价性：** 内联是一个纯拼接，而且只**prepend**、不**append**：判据 ① 与 ③ 说的是 caller 在站点处不提供
任何**挂起类** z 元素也不提供任何 defer 逻辑（后缀与 defer clone 都不存在）⇒ 合并体就是“caller 的同步
前缀 + callee 的 body 原样”。因此**挂起类** z 元素（`z_yield`／`z_call`）的种类与数量与 callee 完全相同，
挂起点顺序也相同；前缀的驱动原语不是挂起点，不参与 `suspend_points` 编号。“语义无变化”
化简为*callee 的 body 在 caller 的帧里跑、实参绑定为 caller 的 SSA 值、结果交回 caller 的结果位置*，
与今天跑在子帧里、结果由 callee 的 `ret` 写同一位置相比，只差帧与落地。这条语义义务靠**引用** pass 的
既有裁定履行：满足判据的站点必然落进
`PlanTables.collectCallTails` 的 `cancel_guard_elided`（`callTailShape` 得 `.direct_return`／
`.zero_width_direct_return`，continuation 是纯 return，无 cleanup child），而 `z-spec.md` §5.5 步骤 4
已授权该形状下 cut 与 no-cut 可观察等价；`.result` 投递意味着两侧写同一位置同一值。**这是证明上的借用，
不是定义**：guard 省列与内联是两条独立轴
（前者在仍存在的站点上省一条检查，后者删掉整层子帧与站点），各自有各自的收益，只是共享“该站点的
取消切断在语义上是空的”这一个事实；因此源码级判据必须是 AIR 级省列判据的**子集**，由 probe 对账
钉住（详见判定档 §5.1）。合并后 caller 的类变成 callee 的类（不混用）；pass 全部从 AIR tag 派生，
不需要新输入，也不需要新 tag。

**边界：** 多站点 caller 与“站点之后还有值操作”（结果投影）不放：前者撞 §1.1 的分类约束（合并体会同时
有 `@yield` 与 `z_call`），后者不是等价变换（cut 会跳过的读与结果板 store 在内联后会执行）。站点处有
live plain defer 也不放：它今天不在 `cancel_guard_elided` 里，内联后成立与否是一个新论证（合并体照常走
正常退出、同一组 defer 跑一次，但要放弃“cleanup 读站点结果位置”这条现行语义）。要支持投影必须把站点
边界结构化保留（一条新 AIR tag），不在本条内做。

**候选修法与验收：** AstGen 记 `z_tail_zcall` 一个 bit（`Zir.Inst.FuncFancy.Bits` 的空位，`is_zfn` 旁）；
③ 的两条 live 事实在站点处取（plain：让 `emitZDeferCleanup` 回报是否发出指令；errdefer：问一次作用域链的
`genDefers` 错误面那一族）。站点计数只数源码 `zcall` 站点，`zfor` 的隐式 `zcall` 站点由“有无 `zfor`”
独立排除（只靠站点计数会把它漏掉）。callee 形状不限 ⇒ 不需要发布 callee 的 shape bit。Sema 在 `expandZCall` 命中时
走 `analyzeCall` 的既有 inline 路径、不发射 `z_call`，并修三处：`sema.fn_ret_ty` 用 callee 实例的 UserRet、
`sema.z_last_zcall` 归零、尾随 `z_hidden_param_count` 个 undef 照旧传；另两条：内联站点的 `recordZCallEdge`
保留（环检测不变），`z_tail_zcall` 跟着当前 body 保存/恢复（链式纯尾体内联到不动点）。收益是整层被内联的 callee body的
`pc`/`params`/`locals` 与参数副本消失（leaf callee：本例 `frame-bytes` `read` 112 → 约 72、`session`
128 → 约 88，参数 store 9 → 4；compositor callee：callee 自己的那三个字段消失，`child` union 宽度不变）。
验收按 `frame-bytes` 的 `params`／`child` 组、`param-load` 计数与 `call-result-placement` 读数，不按墙钟；
钉子见判定档 §9（正例、取消路径、UserRet 三形态 error union／大结构体／`void`、返回类型不一致与
站点处 live errdefer 两个形状必须不内联、站点前已退出块的 `defer` 不阻止内联）。**本特性不新增诊断**：
不满足判据只是不内联、走普通 `zcall` 路径，因此 `tests-reject/rej-zfn-inline.zig` 不变（`inline zfn`
仍然非法——`cc = .inline` 会拿走内联必须保留的 runtime body）。落地时同批把判据写进 `z-spec.md`
（§1.1 分类约束旁与 §5.2）。

### 用 label-based `z_switch_br` 统一 zfn lowered body 的 switch（候选）

**边界：** 非 zfn body 的 pass 只展开 `@spawn`/`@resume`/`@cancel`，其余 AIR 原地保留；那里的
`switch_br`/`loop_switch_br`/`switch_dispatch` 和普通 codegen（`airSwitchDispatch`/
`lowerSwitchDispatch`）不动。普通 fn 的 lowered body 不出现任何 `z_*` 指令（frontend + inserted）：`z_label`/`z_br`/
`z_cond_br`（以及候选 `z_switch_br`）只允许在 zfn body；`z_switch_br` 落地时加进
`Air.isZInsertedTag`，AIR boundary check 的普通 fn 检查用该集合而不是硬编码三标签，不能漏；
`TagSets`/`work/gates/check-tag-placement.py` 约束放置；`Air.isZFrontendTag` 兜底未展开的
`z_call`/`z_yield`/`z_task`/`z_spawn`/`z_resume`/`z_cancel`。只有 zfn body 被完整重写为扁平 CFG：
`z_label`/`z_br`/`z_cond_br`/`z_switch_br` + 原有 `ret`/`unreach`/`trap`；不得残留
`switch_br`/`loop_switch_br`/`switch_dispatch`（也不得残留 `br`/`cond_br`/`switch`/`loop`/
`repeat`）。

**现状：** 当前 AIR 没有 `z_switch_br`。zfn 的 lowered body 里仍有三处 `switch_br`：
- user switch：`Emitter.emitSwitch` 发上游 `switch_br`，每个 case body 是一元素 `z_br` 指向
  `.case_body`/`.switch_else_body` 的 label（`plan_bodies`/`else_jump`）；
- loop switch：`Emitter.emitSwitch` 也发 `switch_br`；head 先 store 初始操作数、开 head label、从槽位
  load，再 switch；`loop_switch_br` 这个源 tag 被消费；
- entry PC dispatch：`FrameLayout.emitEntryDispatch` 发 `switch_br`，case body 同样是单跳 `z_br`，
  else 是 `unreach`。
- loop re-dispatch：源 `switch_dispatch` 由 `Emitter.emitSwitchDispatch` 改写为 store 下一个操作数
  + `z_br` 到 head（`store_filled` 时只发 `z_br`，head 仍要 load 槽位；零位操作数无
  slot/store/head load/比较，head 只有 fold 的 `z_br`）；z lowered body 里没有
  `switch_dispatch`。`store_filled` 和零位这两条已经实现，`z_switch_br` 改造不得移除。普通函数的
  `switch_dispatch` 才走 codegen 的 `airSwitchDispatch`/`lowerSwitchDispatch`（comptime 直接 br /
  jump table / switch 到 case 块）。
- `switch_br` 的 case body 是内联体，不能以 label 为目标，所以每个 case 都有一条 `z_br` 接缝；到
  LLVM 层就是 `Case` 块 → `z_br` 目标块的蹦床，cold 标记停在蹦床上。

因此 lowered body 的控制流 tag 还不是全 z*：user switch/loop switch/entry PC dispatch 仍是
`switch_br`；loop re-dispatch 已经是 `z_br`；`switch_dispatch` 不在 z lowered body 里。普通 fn 的
lowered body 目前已经满足无 `z_*`（`TagSets`/`check-tag-placement.py` 约束；`Air.isZFrontendTag`
兜底）；`z_switch_br` 落地时加进 `isZInsertedTag`，否则普通 fn 的 no-z_* 检查会漏。zfn 还差这三处
`switch_br`。

**候选（用户同意方向，未实现）：** 新增 label-based `z_switch_br`（`z_cond_br` 的多路版），让 zfn
lowered body 的**开关主体**走同一个 tag：
- user switch / loop switch：`Emitter.emitSwitch` 直接发 `z_switch_br`，case 载荷 = items/ranges +
  `label`（+ hint），else = `label`；case body 仍是 `.case_body`/`.switch_else_body` 的 label；
- entry PC dispatch：`FrameLayout.emitEntryDispatch` 发 `z_switch_br`，case 标签就是 entry label 和
  各 continuation label，else 是一个只含 `unreach` 的 `z_label`；
- loop re-dispatch：当前已是 store + `z_br` head（`switch_dispatch` 源 tag 已被改写）；
  `store_filled` 跳过 store、零位操作数无 store 这两条已实现，必须保留；direct `z_switch_br` 分发是
  单独的候选条目，不属于本条的必需范围。`switch_dispatch` 是上游/普通函数的 tag，保留；普通函数的
  `airSwitchDispatch`/`lowerSwitchDispatch` 不动。

这样 AIR 层没有“内联 case 体 → child label”的接缝，codegen 的 case block 直接是
`getZLabelBlock(label)`，cold hint 进 `cold_z_labels`，`airZLabel` 在 case body 入口发标记；
trampoline 消失。完成后 lowered body 的控制流 tag 只剩 `z_label`/`z_br`/`z_cond_br`/`z_switch_br`
（switch 主体；re-dispatch 是 `z_br`，可选 `z_switch_br`）；上游 `switch_br`/`loop_switch_br` 只作为
未 lower 的源 AIR 存在；`switch_dispatch` 也只在未 lower 的源 AIR / 普通函数里出现。普通 AIR 指令
（load/store/call/arith）不变，`z_call`/`z_yield` 仍按挂起点展开；`loop`/`repeat` 是源 AIR 结构，
emitter 仍把它们降成 `z_br`/`z_label`。

**硬约束（用户裁定）：** zfn body 里的 `switch_br` 只能换成 `z_switch_br`；普通函数的 `switch_br` 保留。
禁止用 `z_cond_br` 链/决策树做 interim 或 fallback。那是性能倒退：O(N)/O(log N) 比较，丢掉 `switch`/jump table/范围/权重。`z_switch_br` 未
实现时保留今天的 `switch_br`；实现后 `Emitter.emitSwitch` 若无法生成 `z_switch_br`，按 fail-fast
拒绝，不得降级成 `z_cond_br` 链。`switch_dispatch` 是 re-dispatch，不是多路原语；用 `z_br` 回 head
或 `z_switch_br` 重发 case 标签都可以，但同样不得改成比较链。

**控制流载体（完成后）：** `z_label`（标签）+ `z_br`（跳转）+ `z_cond_br`（二路）+ `z_switch_br`
（多路）构成任意扁平 CFG 的终结子集合；顺序是同一 body 内的 fall-through（无 tag），循环是
`z_label` + 回边（无专用 `z_loop` tag），`continue`/`break` 是边。`z_call`/`z_yield` 是挂起点，
`@spawn`/`@resume`/`@cancel` 是同步驱动原语，不在终结子集合里；`zfor` 是源级循环，其 AIR 仍是
`zcall` + 边。zfn lowered body 的 user switch、loop switch、entry PC dispatch 统一为 `z_switch_br`；loop
re-dispatch 保持 `z_br` 回 head（direct `z_switch_br` 版本见单独候选）；`switch_dispatch` 是源/普通函数
tag，已被 z 路径改写，不在 lowered body。zfn body 的控制流 tag 集合是 `z_label`/`z_br`/`z_cond_br`/
`z_switch_br`，出口是原有的 `ret`/`unreach`/`trap`；非 zfn body 保留普通 AIR。

**为什么不是其他方案：** `airSwitchBr` 的 coalescing 只有 ~20 行，但只覆盖“单跳 case 体”，且保留
`switch_br`+`z_br` 双层模型；`Air.ZLabel.cold`/`z_br` hint 只移动标记，蹦床还在；把 child body
内联进 `switch_br` 的 case 切片会把 switch lowering 和 emitter 的 body walk 缠在一起。entry PC
dispatch 是 `switch_br`；loop re-dispatch 在 z 路径已经是 `z_br` 回 head（普通函数的
`switch_dispatch` 才走 `lowerSwitchDispatch` 的 direct dispatch），direct `z_switch_br` 版本见单独
候选，本条保持 `z_br` head。统一成 `z_switch_br` 后 codegen 只有一条 switch 路径、cold 标记只有一条
落点，也顺手满足“lowered body 全 z*”的边界。`switch_br` 不用 `z_cond_br` 链/决策树 desugar：语义上可以，但会退化成 O(N)/O(log N)
比较，丢掉 `switch`/jump table/范围/权重，`switch_br` 一律换 `z_switch_br`。`switch_dispatch` 可以
用 `z_br` 回 head（语义等价，但会重跑 head 的 switch）；候选选择 `z_switch_br` 重发同一组 case
标签，保留 direct dispatch 并统一形状。

**落地清单（候选）：** `src/Air.zig` 新 tag + `ZSwitchBr` 载荷（case items/ranges + label、else
label、hint 袋；可复用 `SwitchBr.Case` 的 items/ranges 与 hint 编码）；`AirWriter.appendZSwitchBr`；
`Emitter.emitSwitch`（`switch_br`/`loop_switch_br`/folded 三条）；`FrameLayout.emitEntryDispatch`
（PC switch；else 的 `unreach` 放进一个 `z_label`）；`Emitter.emitSwitchDispatch` 保持现有的 store/`store_filled`/零位/`z_br` head 行为（本条不改）；
`src/codegen/llvm.zig` `airZSwitchBr`（case blocks = `getZLabelBlock(label)`；复用
`lowerSwitchDispatch`/jump table/loop switch/权重；cold labels → `cold_z_labels`；`airZLabel` 发
标记）；
`TagSets`、`Air.print`、`types_resolved`、`Liveness`、`Legalize`、`EmittedBody.check`/walk 的终结子/
容器表；`TagSets`/`isZInsertedTag` 把 `z_switch_br` 归为 z-inserted，`work/gates/
check-tag-placement.py` 断言它只出现在 zfn body；AIR boundary check 的普通 fn no-z_* 用
`Air.isZFrontendTag`/`Air.isZInsertedTag`，`z_switch_br` 加进 `isZInsertedTag` 后自动覆盖（不要另写
硬编码三标签）；zfn 的 allowlist 显式列 `z_switch_br`；`InstSchema`/`AllocStorage`/`FailureChannel`/`PlacementAudit`/`BodyPipeline` 的
`switch_dispatch` 形态保留（源 tag/普通函数 codegen）；`Emitter.emitSwitchDispatch` 的 z 改写保留；
普通函数的 `airSwitchDispatch`/`lowerSwitchDispatch` 不动；direct re-dispatch 及其
`switch_dispatch_info` 键见单独候选；`z-spec.md` 的跳转拼写
清单（若仍列 `z_label`/`z_br`/`z_cond_br`）；`port-checklist.md` 的 `src/Air.zig` 行与
`fork-divergence.md`；门 `air-data`/`walk`/`tag-placement`/`dispatch-shape`/`branch-hints`。边界本身用
**AIR 级自检**（不是 LLVM IR）：`BodyPipeline`/`Emitter` 的 `verify`/`EmittedBody.check` 在 lowered
AIR 上扫描：
- `is_zfn`：控制流 tag ⊆ {`z_label`/`z_br`/`z_cond_br`/`z_switch_br`/`ret`/`ret_safe`/`ret_load`/
  `trap`/`unreach`}；不得出现 `switch_br`/`loop_switch_br`/`switch_dispatch`/`br`/`cond_br`/
  `loop`/`repeat`；
- 普通 fn：不得出现任何 `z_*` tag（frontend + inserted）；
- 失败按 fail-fast 拒绝/断言；由 `run-tests`/`run-unit`/`check-release-lowering.sh` 的矩阵触发。
`tag-placement`（source/AST）只保 `TagSets`/`emitBody` 表一致；`dispatch-shape`（LLVM IR）只保
no `indirectbr`/`blockaddress` + switch 存在；它不能区分 `z_br`/`br`、`z_switch_br`/`switch_br`，
所以边界必须在 AIR 上查。当前三处 `switch_br` 是预期红，`z_switch_br` 落地后转绿；普通 fn 无 `z_*`
的检查现在就能开，zfn 的 no-`switch_br` 检查随 `z_switch_br` 开启（或暂时 allowlist 三处，实现后删
除）。
`zTerminatorFollowedByLabel` 的 arm 列表加 `z_switch_br`，`work/gates/check-terminator-arms.py` 的
计数同步；`z_switch_br` 的 codegen 是 `switch` terminator，case/else 直接指向 `z_label` 块，块尾就是
`switch`，不需要额外 `br`。禁止 compare-chain fallback：`Emitter.emitSwitch` 无法生成 `z_switch_br`
时 fail-fast；`dispatch-shape` 断言多 case switch 仍 lower 成 `switch`；`z_switch_br` 的 case/else
labels 直接进 `switch`。实现时同步 `Air.zig` 的 `z_label`/`z_br` 注释、
`AirWriter.appendSwitchBr`、`FrameLayout.emitEntryDispatch`、`Emitter.emitSwitch`/
`emitSwitchDispatch` 的注释。

**验收：** 帧版式/行为不变；`run-tests`/`run-reject`/`run-unit`/`gates` 全绿；AIR 级 boundary check
绿：zfn 控制流 tag 只有 `z_label`/`z_br`/`z_cond_br`/`z_switch_br` + `ret`/`unreach`/`trap`，无
`switch_br`/`loop_switch_br`/`switch_dispatch`/`br`/`cond_br`/`loop`/`repeat`；普通 fn 无 `z_*`；由
`run-tests`/`run-unit`/`check-release-lowering.sh` 触发；`tag-placement`/`dispatch-shape` 仍绿；当前
三处 `switch_br` 是预期红，`z_switch_br` 落地后转绿；zfn lowered body 的控制流 tag 只有
`z_label`/`z_br`/`z_cond_br`/`z_switch_br`，出口只有 `ret`/`unreach`/`trap`；不再
出现 `switch_br`/`loop_switch_br`/`switch_dispatch`（也不出现 `br`/`cond_br`/`switch`/`loop`/
`repeat`）；普通 fn 的 lowered body 无 `z_*`（frontend + inserted，含 `z_switch_br`；用
`isZFrontendTag`/`isZInsertedTag` 检查，不硬编码），`z_switch_br` 只出现在 zfn body，
`tag-placement`/`check-tag-placement.py` 绿；非 zfn body 的普通 AIR 不变；
`switch_dispatch` 本来就不在 z lowered body（源 tag 已改写成 `z_br` head）；普通函数的
`switch_dispatch` codegen 不变；entry PC dispatch、user switch、loop switch 三条路径各有一条
`z_switch_br`；loop re-dispatch 保持 `z_br` 回 head；`store_filled`（无 store、有 head load）/
零位（无 slot/store/load/比较）路径的现有测试/门继续绿（不得退化）；direct 版本见单独候选；新钉子覆盖 zfn switch 的冷 case/else、loop switch、零位 folded switch：cold marker
的块是 case body 的 `z_label`，IR 里没有 `Case`/`Default` trampoline；`print<block-freq>` 冷块在
case body；`branch-hints` 门加“marker 所在块 == case body label”的断言；`z_switch_br` 后的
`z_label` 通过 `zTerminatorFollowedByLabel`，`check-terminator-arms.py` 绿；`z_switch_br` 块尾是
`switch`，没有多余的 `br`。IR 形状钉子：多 case 的 zfn switch（source/entry/loop）在 LLVM IR 里是
`switch`，不是 `icmp`+`br` 链；`dispatch-shape` 或新门断言 lowered AIR 不出现由 `switch_br` 展开的
`z_cond_br` 链；`z_switch_br` 的 case items/ranges/hints 原样进 `switch`。

### cold 标记的记录与消费之间补断言（加固）

**现状：** `FuncGen.cold_z_labels` 在 `airZCondBr` 记下冷目标的 label，`airZLabel` 打开该块时发
`llvm.assume`。生效前提是“该 label 的 `z_label` 在 branch 之后才被发射”，今天由三个站点各自保证
（`Emitter.emitCondBrArm`／`emitTryArm`／`emitCancelGuard` 都是先 append branch、再 `emitBody` 子体），
但两处代码之间没有断言：将来谁把子体提前发射，标记就静默缺失，只有 `branch-hints` 钉住的形状会红。
条目本身也不消费：`contains` 命中后不删，重复 label 会再发一条 assume（`EmittedBody` 拒绝重复 label，
今天到不了，但那是另一条不变量在兜）。

**做法：**（1）`airZLabel` 改用 `fetchRemove` 消费条目；（2）`airZCondBr` 记录前
`alwaysAssert(!self.z_label_blocks.contains(label))`，把“记录晚于块创建”变成 fail-fast，
`airZLabel` 的 docstring 同时补上 cold 标记这个例外（它今天写的是“No idempotence special
case”）；（3）`work/gates/check-zcall-tail-cancel.py` 接受冷标记时，另一侧（continuation）仍要断言
`.likely` 的权重，与 `check-branch-hint.py` 的 ordinary 对照对齐——今天只判“有标记即可”，权重丢了也绿。

**验收：** 行为不变（只把静默路径变成断言）；`branch-hints`／`param-load`／`zcall-tail-cancel` 三门
继续绿；keyword 子集跑 `branch try cancel` 即可（纯加固，不动 AIR 形状与帧版式）。

### loop switch re-dispatch 的直接分发（候选）

**现状：** zfn 的 loop switch 头部用 `switch_br`（`z_switch_br` 落地后）做初始分发；`continue`
对应的源 `switch_dispatch` 由 `Emitter.emitSwitchDispatch` 改写成 store 下一个操作数 + `z_br` 到
head，head 从槽位 load 后重新 switch。两条优化已经实现，必须保留：
- `store_filled`：callee 已把结果写进槽位，store 跳过，只发 `z_br` head；
- 零位操作数：无槽位，无 store，也无 head load/比较；只发 `z_br` head，head 只有 fold 的
  `z_br`（或零 case 的 else `z_br`）。

普通函数的 `switch_dispatch` 走 codegen 的 `airSwitchDispatch`/`lowerSwitchDispatch`，已经有 direct
dispatch：comptime 已知目标直接 `br`、jump table、`switch` 到 case blocks；z pass 目前没有用这条路径。

**候选（未实现）：** `z_switch_br` 落地后，把 z pass 的 `z_br` head 换成 `z_switch_br` 直接分发：
- 非 `store_filled`：store 下一个操作数到槽位，用操作数（或从槽位 load）做 `z_switch_br` 的 operand；
- `store_filled`：不 store，从槽位 load 出 dispatch 值，做 `z_switch_br`；
- 零位/零 case/folded：保持 `z_br` head（或 folded case 的 `z_br`），不生成 switch，也不 load/比较；
- `switch_dispatch_info` 以 head 的 `z_switch_br` 为键，复用 `lowerSwitchDispatch`/jump table/权重；
- case 标签直接是 case body 的 `z_label`，去掉 `Case` trampoline；cold 标记落在 case body。

**不做什么：** 非 zfn body 只展开 `@spawn`/`@resume`/`@cancel`，其余 AIR 原地保留；不改普通函数的
`airSwitchDispatch`/`lowerSwitchDispatch`；不把 `switch_dispatch` 从 `Air.Inst.Tag` 删除（普通函数仍
用）；不把 zfn 的 switch 改成 `z_cond_br` 比较链（硬约束）；不移除 `store_filled`/零位操作数的现有
优化。

**验收：** `store_filled`（无 store、有 head load）/零位（无 slot/store/load/比较）路径的现有测试/
门继续绿；direct re-dispatch 的 LLVM IR 是
`switch`/jump table，不是比较链；cold marker 在 case body 的 `z_label`；`run-tests`/`run-reject`/
`run-unit`/`gates` 全绿；帧版式/行为不变。

### no-crossing 用户参数改走机器实参（减少每层 `frame.params` 落盘）

**术语：** `no-crossing` 指一个用户参数**只在 callee 的首次 drive 内被消费**（静态判据：以它的
`.arg` 定义为源，每一个 reader 与它之间都没有挂起点跨越，`SuspendCrossing.none`）。判据是**流程上的
切分**，不是文本位置：读在源码里写得早、却被循环回边重执行时，它仍跨了挂起点，不能进这一档。

命名建议（实现时按此落，避免一词多义）：事实用 `ParamPassing = enum { no_route, machine_arg, frame_arg }` 发布（与 `AllocStorage.decidePlacement`
同形，决策函数 `ParamPassing.decide`），表名 `zcu.zfn_param_passing`（func 实例 → 每参数一档，与
`zfn_frame_types` 同批）——用一个三态枚举发布，就不必再另立一个取反的布尔（`!no_crossing` 这种双重
否定在用例处很难读）。三档都是**传递路径**名：`machine_arg` 走机器实参列表，`frame_arg` 走
`frame.params` 的一个槽（槽本身仍叫 param slot，`_slot` 继续只表示版式单元）。`machine` 与本节的正文
同词；`ABI` 在本仓已指 zfn 的三个隐藏参数（`task`/`frame`/`result`），传递路径不借这个词，`native` 会与
native target 混淆；`frame_slot` 这个拼法在源码里已被 `SpillAnalysis.frame_slot_type_ids` 占用。散文里叫
“走 `frame.params` 路径”或“走机器实参路径”，不用“通道”（那个词在 `FailureChannel` 里已归失败报告）；
`no-route` 与 `no-crossing` 构成对仗：前者不占任何传递路径，后者不跨挂起。

**现状：** 未实现，候选讨论项。lowered zfn 的机器签名固定为 `(task, frame, result)`，用户实参只有帧
这一条传参路径（`z-spec.md` §3.1「隐藏参数的存储契约」），所以每层 `zcall` 都把 callee 的每个占槽实参
store 进 `children.c{k}.params`，callee 序言再按槽 load 回来（`CallSite.appendUserParamStores`、
`TypeFacts.paramNeedsSlot`）。这份副本是跨 drive 恢复的持久状态，lower 侧消不掉。

它是**参数开销的第二个杠杆**，与「纯尾 `zcall` 的站点内联」互补而不重叠：内联改的是**层数**（整个被
内联体的传参路径消失——实参变成 caller 的 SSA 值，不再跨帧边界）；本条改的是**每层里哪些参数需要走
`frame.params` 路径**（而不是机器实参路径）。两者叠起来的效果是：链路内联到一层，那一层里
no-crossing 的参数也不再花钱。这也对应参数区（`params`）现在是帧里唯一还没被按需机制碰到的大
块：`pc`/`locals`/`child` 已有 promotion／spill／union 那一套。

**机理：** 参数槽存在的前提是“callee 在任意一次 drive 上都可能需要它”。但一个参数如果**全部读都在该
函数自己的首个挂起点（`@yield` 或 `zcall`）之前**（`tests/event-loop-task-contract.zig` 里 `request`
的 5 个、`read` 的 4 个都是），它的值只需在进入该函数的那一次 drive 里存在：caller 在调用点已经把它
拿在手上，按机器实参传即可，callee 序言直接用——**不占槽、不落盘、不需要 read-back**。

判据要按 CFG 写，不能按运行时事件或文本位置写：以 callee 的 `.arg` 定义为源，**每一个 reader 与它之间都
没有挂起点跨越**（`SuspendCrossing.none`）。

两个容易读错的地方，都以这条 CFG 判据为准：

- **`zcall` 的 setup 段在挂起点之前**：展开顺序是“子帧 pc 重置 → store args → 标定恢复点 → call”
  （`z-spec.md` §5.2），恢复点在 arg-store **之后**，所以一个参数被当作某个 `zcall` 的实参用掉，仍属于
  no-crossing，**可以走机器实参路径**；而它在 setup 里的那种 store 恰好就是本杠杆要去掉的那
  一次拷贝（值从机器实参直接落进子帧槽，caller 侧不再需要自己的槽）。
- **循环里的 `zcall` 不算**：它的 setup 在后续 drive 里会重执行（有循环回边），对参数来说就是“跨越了
  挂起点” ⇒ 仍需帧槽。这正是“首个挂起点之前”只能当直观说法、判据必须看跨越的原因；同理，循环体里
  跟在 `@yield` 之后的读也是这一类。

它和寄存器值放置跑的是同一个分析（`SuspendCrossing`／`EmissionOrder`），不需要新表；也不要退成“读在
entry body”：一个 body 里可以有挂起点，单位是 segment。与 `paramNeedsSlot` 合并成一个更大的“这个参数
怎么传”判定（同样跳过一个可能值的参数）。

判据落在 **callee 侧**，别与 caller 侧混：resume 不重跑 setup，续点只用 `(task, frame, result)` ——
三个值都从 caller 自己的机器实参、`task.alloc_align` 派生的帧地址、与 `ret_ptr`／`.rederived` 的
结果位置步骤得来，**不读 `children.c{k}.params`**。所以“值改走机器实参”不需要 caller 多留任何东西；
而子帧那些槽能不能不建，只取决于 callee 是否在后续 drive 里还读它们。反过来，若 caller 自己在站点
之后还要读自己的参数，那是 caller 自己参数的槽问题，与子帧 params 无关，值照样能走机器实参传给
callee。

**边界：** 改的是机器签名与初始化步骤，不是局部优化：`FrameSignature` 的签名形状、prologue 的参数来源、
`@spawn` 的首入存参（`z-spec.md` §5.1 步骤 4）与 `zcall` 展开的步骤 2（§5.2）都明文写的是“store
args → frame.params 槽”，要一并改；`root` 的帧同样受益（spawn 也要存 root 参数槽）。槽位游标必须把
“走机器实参”的参数像今天的零宽度参数一样跳过，否则 `paramSlotFieldAt(slot_pos)` 会整体偏位；
`assertPrologueSlotsWritten`、`param-load` 与 `check-param-load.py` 的计数口径、以及 `tests/` 与
`tests-reject/` 里钉参数槽形状的用例都要同批跟改。callee 的事实按 func 实例发布（与
`zcu.zfn_frame_types` 同批），必须是 per-参数 bit 而不是整函数开关，否则一个跨挂起读就把整层打回原状。

**站点形状必须变成两条 call。** 扁平化后的 body 里分支不携带值（`Air.ZBr = ZLabel = { id }`，跨 label
的值必须经过 storage，这就是 `FrameSlotSource.value_container` 存在的理由），而续点 label 就在 call
之前，于是单一 call 的两条前驱无法共用一个实参：带真实值的 call 在续点路径上定义不支配它（AIR 非法），
带 `undef` 的 call 在 setup 路径上丢了值。所以按路径各发一条：

```
setup:    [算实参] → [子帧 pc 重置] → [store 占槽实参] → pc = R+1
          call callee(task, frame, result, a1, a2)        ; 真实实参
          检查 DriveStatus → yielded / done（跳 continuation 或 done）
R (label): call callee(task, frame, result, undef, undef) ; setup 一律不重做
          检查 DriveStatus → 同一个 continuation / done
```

两条 call 共用同一批 `(task, frame, result)`（都来自本 body 的机器实参、`task.alloc_align` 派生的
帧地址与 `ret_ptr`／`.rederived` 的结果位置，支配两处）与同一个 continuation/done label（控制合并靠
label，合法）；只有 DriveStatus 检查需要重复。代价是每站点每次 drive 多一条 call 与一次比较，换来
N 条 store + N 条 load + N 个槽位。另一条“单 call”编码是把值放进 entry-zone stack（per-drive alloca）
让 call 从那里读——两条路径都“有定义”，但 store/load 数量不变、只省帧字节，收益退化，不建议。

**续点那条 call 填 `undef` 是唯一自洽的写法，不是退而求其次。** 同一判据沿链传递：上一层把值填进该实参
的那次读也在它自己的首个挂起点之前 ⇒ 它自己也不会保留槽。于是 callee 被 resume 时，caller 那边这个值
在寄存器、槽、SSA 里都不存在——不是“不传”，是没有东西可传。而每个 zfn 只有一个 lowered body、一份固定
签名 ⇒ 每条 call 都必须填满形参 ⇒ 拿不到值的那条路径只能填带类型的 `undef`（`pt.undefValue(param_ty)`，
与 `zirZSpawn` 给三个隐藏参数填 `undef` 同一个写法）。

但规则的根据**不是“来源没槽”，而是“来源的定义在 entry 段”**，且第二条 call **不分情况**地填 `undef`：

| 实参来源 | 续点上可不可得 | 第二条 call |
|---|---|---|
| caller 自己的机器形参（同一判据传递 ⇒ 它自己也不留槽） | 不可得 | `undef` |
| caller 自己的局部（读不跨挂起 ⇒ 不因 liveness 提升、不 spill） | 不可得 | `undef` |
| caller 的局部因别的原因被提升（地址逃逸进可挂起的 callee 等） | 可得（在 caller 的帧里） | 仍填 `undef` |
| 常量或入口段内的纯 SSA 值 | 可得 | 仍填 `undef` |

后两行的理由是判据在 **callee 侧**（它不读）：materialize 是纯浪费，而按“能不能拿到”分情况等于把可用性
变成第二个判据，与正确性无关。`undef` 按 callee 声明的形参类型构造（`CallArg.param_ty` 就是那个类型，
不需要新查表）。自洽性检查：能走这条路径的实参其地址不会逃逸进 callee 的跨挂起读——否则 callee 的读集
不满足 no-crossing，该参数本来就会保留槽，所以 spec §6.7 支持的“指针实参跨挂起使用”不受影响。

最直接的对照样本（也是 `alloc` 进不进帧的两条动因）：

```zig
var a: u32 = 0;
zcall foo(&a);   // 地址逃逸 ⇒ a 进帧（FrameSlotSource.alloc，reason=address_escape）：
                 // callee 可能挂起，指针得在后续 drive 仍指向有效字节
zcall foo(a);    // 值语义 ⇒ a 留栈（alloc_stack），只有值被 copy 进 foo 的 params 槽
```

`a` 的放置是两条独立判据的析取：地址逃逸（`AllocStorage` 的 useRole／escape）与读跨挂起
（`SuspendCrossing`）；而指针形参自己是否保留槽只看 callee 的读集。两者不在同一层，互不推导。
因此这条参数的活区间整段落在“链上各层的 entry 段”内；任何一层在自己首个挂起点之后读它，就在那一层钉
一个槽（机器实参路径对那个 callee 关闭，上一层照常传值、只是写进槽）。

**改动面（四块，缺一块就跑不起来）：**

1. **callee 发布 per-参数事实**：按 func 实例（泛型不同实例的读集可能不同）发布 `ParamPassing`
   （`no_route`／`machine_arg`／`frame_arg`），与 `zcu.zfn_frame_types` 同批发布、同一时刻可读
   （`CallSite.decode` 的 `ensureFuncBodyUpToDate` 之后）。
2. **lowered 签名**：用户参数前缀里保留走 `machine_arg` 的用户参数（按声明顺序；隐藏三参仍尾随，绝不把
   它们挪到三参之后）；`callconv(.zroot)` 的 zfn 恒不产生任何 `machine_arg`（见下文裁定）。
3. **caller 站点分两条 call**：setup 那条把所有参数按各自路径填进（`frame.params` 或机器实参，每参数
   恰好一条）；续体那条的机器参数一律 `undef`。
4. **drive 层：一行不改**。`@spawn` 首驱与 `@resume`／`@cancel` 的重驱都经 head 的 erased 3 参 `entry`
   （`TaskSpawn` 的 `appendCall(head.entry_val_inst, …)` 就是首驱），而 `.zroot` 的 zfn 永远只有隐藏三参
   （不带机器实参）⇒ `TaskHead`／`TaskSpawn`／`TaskDrive` 与 `@Task()` 的统一性全部维持原样，spec §3 的
   `(task, frame, result)` 描述也不需改。

与内联不冲突也不重叠：内联后，被内联的 callee body的参数变成 caller 的 SSA 值，根本不经过任何传参路径；而 callee
自己的 body 仍按它自己发布的读集决定签名（供其他站点与 `@spawn` 用）。

**root 侧的 `entry` 统一性：为什么触发必须是静态的。** 三条硬事实：① `TaskHead.resolve` 把
`entry` 硬校验为 `*const fn (*anyopaque, *anyopaque, ?*anyopaque) DriveStatus`，不符即
`abortCompilation`；② `@Task()` 每次编译只有一个类型（`zcu.z_ctx_ty`），所以所有 root 的入口签名必须
统一；③ spawn 的首驱**也**经这条 erased 3 参 call（不是直接调 body），所以首驱也带不了额外实参。
⇒ root zfn 一旦把参数放进机器实参列表，`head.entry` 就表达不了它。

“一旦被 `@spawn` 用过就关闭机器实参路径”这个方向是对的（zcall 只认 callee 发布的事实，head 与
drive 层零改动，对用户透明），但它把判决放到了一个**依赖发现顺序**的时刻上：一个 zcall 可以在文件 B
里先把 callee 的 body 降下来（发布 `machine_arg`），而文件 C 的 `@spawn f` 还没被分析——反过来也一样。
结果就是同一份源码在冷/热 cache 上可能得到**不同的签名与不同的代码**，与“判据不得依赖分析顺序/cache
状态”相违（`frame-bytes` 读数也会跟着漂）——所以触发必须是静态的，候选如下表。

**也不能靠“发现后重新降层、替换那份 AIR”收场。** 被改的 callee 的降层结果已被四类消费者吃掉：

1. 它自己的每个 `zcall` 站点——参数 store 的槽序号（`paramSlotFieldAt(slot_pos)`）、child call 的
   实参个数、子帧 pc 槽偏移，都要逐站点重写；
2. 每个 caller 的帧——child 槽**内嵌**该帧类型 ⇒ 帧字节/对齐改变，逐级上溯整个 zcall 反向可达集；
3. 每个 `@spawn` 站点——`alloc_size` 是**编进 spawner AIR 的常量**（`alignForward(@sizeOf(@Task()), A)
   + frame_size(f)`），跨 body 的常量重写；
4. **codegen 已处理的 body**——`ensureFuncBodyUpToDate` 在 codegen 里也会被调，lowered AIR 很可能
   已经进了 LLVM，**不可撤销**。

根本原因不是工作量：**这是一条逆向依赖**。降层的依赖方向是 callee → caller，而且靠**顺序**强制
（`CallSite.decode` 先 `ensureFuncBodyUpToDate(callee)`，然后才读 `zfn_frame_types`、定 child 槽、发
call）；“谁被 spawn 过”是一条 caller → callee 的事实，在降层序里是**回边**——与框架环判定否掉的那种
环同型。可写成一条通用判据：**降层的输入必须在降层那一刻已经完整**，任一 `lowerFnBody` 读的事实只能
来自（a）它自己的 body，或（b）拓扑序上已完成的上游（callee／已发布的 `z_ctx_ty`／实例化时登记的
UserRet）；晚发现的 caller→callee 事实不能参与机器签名的决定（运行期的形态就是
`Pass.lowerFnBody` 那句“zfn body lowered before Sema validated its context type”的自检）。所以触发必须是
**静态**的。

| 触发 | 静态？ | 代价 |
|---|---|---|
| **声明处 `callconv(.zroot)`**（仅此类 zfn 可作 task 入口） | 是 | **取此条**（裁定与代价见本节末） |
| **为 root 生成 3 参蹦床** | 是 | 不做；判词与重开判据在 `closed-issues.md` |
| 类型触发（UserRet 等于 `ZContext.Result` 就视为潜在 root） | 是 | 零语法改动，但过保守；本语料 `Result = u32` 会把 `read`／`write` 一起封掉。可当“先把杠杆跑通”的临时判据，将来换标记时只换这一处 |
| 新关键字（`root zfn`） | 是 | 语义同 `callconv(.zroot)`，但词法/解析/关键字表面更大 |
| 全模块 `@spawn` 预扫描 | 需先 AstGen 全部文件 | 贵；按名 over-approximate 会误伤同名函数 |
| 保守“任何 zfn 都可能被 spawn” | 是 | 杠杆失效 |
| 统一第 4 参 `args: ?*anyopaque`（staging 块） | 是 | head/spec 只改一次，但值仍走内存：store/load 数量不变，**只省帧槽** |

**裁定（用户裁定，2026-12-08）：取候选一，`callconv(.zroot)`。** 理由：综合改动量最小、对用户代码
起**显式标注**作用、摩擦最低；并且给 `@spawn` 增加了**第二个校验维度**——今天只判“目标 root 的 UserRet
与 `ZContext.Result` eql”，加上 cc 后是“既是 `.zroot`，UserRet 又与 Result eql”，两者都静态、都在
spawn 点报错。

名字取 `.zroot`：用户面的 z 关键字与 builtin 都连写（`zcall`／`zfn`／`@spawn`），marker 与它们
同一风格；`root` 在本仓是术语表正条（`root zfn`／`root frame`），一个含义；`entry` 已被四个活概念
占用（`Task.entry` 这个 head 里的运行期字段、entry-zone 栈区、`no-crossing` 定义里的 entry segment、
`SuspensionGraph.driveRootsAtOrBefore` 的 `entry_root`），所以 marker 不用 `entry` 系。诊断串直接用
术语表原话（`"only a root zfn can be the target of @spawn"`）。

派生的要点（实现时逐条对）：

- **AstGen**：`zfn must use auto calling convention` 改为“只接受 `auto` 或 `.zroot`”，其余仍拒；普通
  `fn` 写 `.zroot` 一律拒（只有 zfn 能用这个角色标记），报文归 `rej-*` 重钉。
- **`@spawn` 前置条件**：`callee.cc == .zroot` **且** UserRet 与 Result eql（两条各自独立诊断）；
  预期 `rej-*` 首错漂移 ⇒ `annot` 门重钉。
- **与纯尾内联正交**：`.zroot` 只标 task 入口角色，不改变 body 形状；被标记的 zfn 作为 caller 时，纯尾
  `zcall` 的判定与内联照常发生（见「纯尾 `zcall` 的站点内联」条）。
- **`zcall` 不看 cc**：`.zroot` 只标 task 入口资格，不限制这个 zfn 作为别的 zfn 的 callee；`zcall` 只
  按 callee 发布的 `ParamPassing` 事实决定实参走哪条通道（`.zroot` 的 callee 要有 erased 3 参入口，
  因此它的参数全是 `frame_arg`）。它的 lowered body 与帧照旧发布。
- **`ParamPassing.decide`**：`.zroot` 的 zfn 恒不产生 `machine_arg`（它的每个占槽参数都是 `frame_arg`，
  因为它只能有 3 参入口）——这条只看 cc，与它的 body 读集无关。
- **`isZFn` 仍是唯一 zfn 判别位**：cc 是正交的角色标记，不得拿 cc 当 zfn 谓词（也不另建旁表）。
- **不变的面**：`TaskHead`／`TaskSpawn`／`TaskDrive`／`@Task()` 的统一性、spec §3 的三参描述。
- **代价**：`std.builtin.CallingConvention`（上游共享文件，`port-checklist.md` 加 pin）加一成员，且它
  被 `Type.zig`／codegen／target 的 exhaustive switch 分类——修法统一是“按 `.auto` 处理”，编译器会
  点名每一处；语料迁移（所有被 spawn 的 zfn 加标记，含 `tests/lib/`）；spec §1.1（声明形式与签名措辞）、
  §4（反射：root zfn 的 `calling_convention` 不再是 `auto`）、§5.1（spawn 前置条件）、§5.2（zcall 不读
  cc，只看 callee 的参数事实）同批改；`lib/std/builtin.zig` 首次进入上游改动面 ⇒ 同批更新
  `fork-divergence.md` 的 §1 总账与 §2 分组计数。
- **保留的损失**：root 自己的参数仍走帧（本例 1–2 个），这是选本方案的已知取舍；要消掉它得走
  “为 root 生成 3 参蹦床”那条（判词与重开判据在 `closed-issues.md`）。

另一条零语法退路仍可作临时判据：类型触发（UserRet 等于 `ZContext.Result` 就视为潜在 root）。静态、
顺序无关，但本语料 `Result = u32` 会把 `read`／`write` 一起封掉；将来换标记时**只换这一处判据**。

**实现顺序（前两步先做，两条杠杆的改动面几乎不相交）：**

1. **`callconv(.zroot)`，独立可落**：`CallingConvention` 成员 + 各处按 `.auto` 分类 + AstGen 放行 +
   `@spawn` 双校验 + 语料迁移 + spec §1.1／§4／§5.1 + `rej-*` 重钉。除新增诊断外**行为不变** ⇒ 全量矩阵
   应保持绿；先做它，后面那个大 diff 就不会混进语料迁移的噪声。
2. **只读地发布 `ParamPassing`**：用现成的 `SuspendCrossing` 算每个 `.arg` 的读集 → 填 `ParamPassing`
   → 与 `zfn_frame_types` 同批发布 → 加一条 `param-crossing: func=… def=… crossing=… passing=…` 日志与
   对其计数的门（形状比照 `param-load` / `check-param-load.py`；门同时断言 `crossing=none ⇒
   passing=machine_arg`，`no_route` 除外）。此刻所有占槽参数仍是 `frame_arg`，功能零变化，
   但它**就是普查读数**（多少参数是 no-crossing、能省多少 B 与多少 store），也是回退点。
3. **签名与站点（第一次真实功能变化）**：`FrameSignature` 追加机器参数 → `FrameLayout` 与
   `paramSlotFieldAt` 跳过 `machine_arg` → `CallSite.appendUserParamStores` 跳过 → prologue 从机器实参
   取值 → `Emitter.emitChildCall` 拆 setup／续体两条 call（后者机器参数填 `undef`）→ `param-load` 与
   `check-param-load.py` 的口径跟改。这一步**不要**混进内联，失败才可归因。
4. **验收与钉子**：用步骤 2 的读数当基线，对比 `frame-bytes` 的 `params`／`child` 组与 `param-load`
   计数；钉子按本条“收益与验收”那几条（`undef` 误填、`&a` 负向对照、`.zroot` 的 root 参数仍走帧）。

**纯尾内联在这条线之外**：它的改动面是 AstGen（`z_tail_zcall` bit）与 `Sema.expandZCall`／`analyzeCall`，
不碰 `PlanTables`／`FrameSignature`／`FrameLayout`／`CallSite`／`Emitter` ——两者唯一共享的是 spec 条文与
语料。所以它可以与步骤 3／4 并行，但**读数要分步取**：内联会先让部分层的参数消失，混在一起测就分不
清收益归谁。

**内部不变量审计："lowered zfn 只有三个 LLVM 参数"这条假设的落脚点。** 整条链路只有一个所有者：
`Type.zAbiHiddenStart(is_zfn, count) = count - z_hidden_param_count`（隐藏三参**尾随**）与
`codegen/llvm.zig` 的 `iterateParamTypes` 里那句 `zig_index = hidden_start` ——那是**唯一**的窄化点，
注释写明“prototypes/args/calls 自然一致”。所以只要守住两条约束，改动就很小：

1. **机器参数不使用新位置**：它们本来就在类型用户参数前缀里（声明顺序），只是不再被窄化掉；绝不把
   它们追加到隐藏三参之后。否则 `zAbiHiddenStart` 及其全部消费者一起错（Sema 的 `checkZCallArity`、
   `analyzeCall` 的 `trailing_undefs`、`CallSite.decode` 的 `user_arg_len`、`TaskSpawn`、
   `BodyPipeline`）。
2. **类型不变**：`fn_info.param_types` 仍是“用户参数 + 三参”，所以 `@typeInfo(@TypeOf(f))."fn".params`
   的反射面、`isZFn` 判别位、以及所有 `len - 3` 的算术全部不动。变的是**机器原型窄化多少**。

按这一点逐处对（凡写“不变”的都因为它是按索引/按 zig 参数空间算的）：

| 位置 | 现状 | 改动 |
|---|---|---|
| `iterateParamTypes`（`zig_index = hidden_start`） | 丢掉全部用户参数 | 改为逐参判定：`frame_arg` 丢（同今天的 `no_bits` 臂）、`machine_arg` 留 |
| `FuncGen.airArg`（`z_arg_ordinal` 步进） | 前导用户参数 -> 造 `undef`；隐藏三参 -> 真 LLVM 实参 | 按同一谓词：`frame_arg` 仍 `undef`，`machine_arg` 取 `self.args[…]` |
| 发出的 call 的实参顺序 | `(task, frame, result)` | `(machine_arg…, task, frame, result)`（与原型同序）；`Emitter.emitChildCall` 与站点 setup 改；root 无 `machine_arg` ⇒ `TaskSpawn` 不变 |
| `z_hidden_llvm_args[]` 采集与 `assert(count == 3)` | 采集隐藏三参的 LLVM 实参序号 | 不变：它只计隐藏三参，序号自动后移 |
| `addZfnHiddenParamAttrs`／`assertHiddenRegionsStayTyped` | 接受三个 LLVM 实参序号 | 不变（全按传进来的号） |
| DWARF subroutine type（`first_param..last_param = 0..hidden_start`） | 描述**源码**签名（用户参数），三参作为局部变量 | 不变；它本来就在 zig 参数空间 |
| 前导用户参数的 debug info | 无 LLVM 实参 ⇒ `airArg` 造 `undef`，记录无实际值 | **可改进**：`machine_arg` 现在有真实实参，可以变成真正的形参 DI；`docs/discussions/2026-12-05-zfn-debug-info.md` 与相关钉子同批复核 |
| `work/gates/check-zfn-abi-attrs.py` | 按“参数表 == 隐藏三参 (+trace)” 识别 zfn | 改成“参数表**以**隐藏三参结尾（或倒数三个），从尾部取序号” |
| `TaskHead.entry` 的 3 参校验、`@Task()` 唯一性 | 硬校验三参 | 不变：root 永远无 `machine_arg`（`.zroot` 只看 cc） |

**结论（审计层面）：** 这条不变量不需要推翻，只需把“**窄化掉全部用户参数**”改成“**窄化掉
`frame_arg` 的用户参数**”——点就在 `iterateParamTypes` 与 `airArg` 两处，其余全部因为“按索引/按 zig
参数空间”而自动跟随。

**裁定（用户裁定，2026-12-08）：取窄化方案。** 三种形态放在三条轴上比：

| 形态 | 机器参数寄存器 | `frame.params` 字节 + store/load | 跨模块事实 |
|---|---|---|---|
| 固定三参（今天的基线，不是选项） | 最小（恒 3） | 最大：每个占槽参数 1 槽 + 1 store + ≥1 load | 无 |
| **窄化（取此条）** | ∝ `machine_arg` 数 | ∝ `frame_arg` 数（`no-crossing` 的参数归零） | `machine_arg` 每参一档 + 一个计数的门 |
| 全量机器实参（不窄化） | ∝ **全部用户参数**（每次 resume 那条 call 也要为它们占 `undef` 位） | 只 ∝ 跨挂起参数（store 移到 callee 的 entry 臂） | 无 |

窄化与全量在**内存轴**上等价（`no-crossing` 的参数两边都是 0 槽 0 store/load），差别在**寄存器轴**：
机器实参位置是**每次 call**都要占的，而 `frame.params` 只在首入写一次，所以把参数放进机器实参要按
“每 call × 每参数”付寄存器，而省下的槽只按“首入一次”付——全量机器实参把这条算反了。窄化只需额外一个
发布表，而那条窄化本身只有 `iterateParamTypes` + `airArg` 两处。⇒ 取窄化；全量机器实参的重开判据：若
实现中发现窄化必须
动到“`iterateParamTypes` + `airArg` + LLVM 门 + debug-info 面”之外的东西（审计漏项），再回来重算这笔账。

**收益与验收：** 每层省掉 no-crossing 参数的槽与 store/load（上述语料里每请求 9 条 store/load 全部
属于这一类）。与内联叠加时收益不重叠但互补：内联消掉一层，本条消掉剩下各层的 no-crossing 部分。落地
前先给出普查读数（多少参数是 no-crossing、省多少 B 与多少 store），用 `frame-bytes` 的 `params` 组与
`param-load` 计数；动机器签名前必须有 `z-spec.md` §3.1／§4／§5.1／§5.2 的条文改写、`tests/` 正例与
`tests-reject/` 改钉清单。钉子必须包含一条：leaf 在自己的 entry 段读参数、并至少挂起一次后仍用该值
（值必须仍是原值）——`undef` 若被误填到 setup 那条 call 上，行为是静默错值而不是报错，只有这条用例
能抽得出来。

## 2. 当前水线（唯一基准）

指纹 `01ab46df9a6735fff8b23b69c2c2e96be7476823addb1adbc92e5659bae26b18`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-09 注释同步）：源码注释与词表跟已落地的 cold 标记对齐——`Emitter.emitTryArm` 的
try 冷臂、`Air.ZCondBr` 的载荷注、`glossary` 的 cancel guard 行。本次只改注释，行为不变，所以全量
读数沿用上一指纹（报数口径 = 上一轮全量 + 本轮子集）。
当前树的指纹以 `build/stage3/.source-stamp` 为准（`docs/`、`tests/`、`work/` 不在指纹范围内；
任何 `src/`、`lib/std/` 编辑都会前进它）。

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug；`gates.sh --preflight` 24/24）。
- 结构门：`./work/gates.sh` **pass=60 red=0 skip=0**；`branch-hints`（callsite `cold` 属性）、
  `param-load` 与 `zcall-tail-cancel`（cleanup 冷边）正是本次对齐的对象。
- 矩阵：keyword 子集 `branch try cancel` **77/77 PASS**；未跑的模式不隐含通过。

上一指纹 `c61d5538aac7314436a1d3e89667e956c3ccc43e648e3099aec73b2af357dbf8`（cold 块级标记两步
落地）的全量读数：`run-tests` **815/815 PASS**、`run-reject` **147/147 REJECT**、`run-unit`
**152/152 PASS**、`gates.sh` **pass=60 red=0 skip=0**。实现要点：`llvm.assume` 的 `"cold"` operand
bundle 换成 callsite `cold` 属性（LLVM 20 只消费后者）；`z_cond_br` 冷 prong 由 pass 的
per-occurrence body 断言 + `airZLabel` 在 label 入口发标记，shared `done_label` 仍走权重；cleanup
body 的取消冷边升为 `.cold`；switch trampoline 的 case body 落点仍是 open 条目（`z_switch_br` 候选）。

再上一指纹 `84311afbece90e250195970b6b2245c296c8c64d7ed2953a2f8485d65b2cb2e6`（drive guard 失败臂
定型）的全量读数：`run-tests` **815/815 PASS**、`run-reject` **147/147 REJECT**、`run-unit`
**152/152 PASS**、`gates.sh` **pass=60 red=0 skip=0**。实现要点：失败臂按 safety mode 定型
（`call panic; unreach`；后端无 `.panic_fn` 或 panic 声明缺失时退 `.trap`，与 `Sema.safetyPanic`
同路；无 safety 时裸 `unreach`），三行决定表由 `test-unit` 的 `guardFailureArm` 表钉住；`pc` 派发的
越界臂仍是裸 `unreach`，注释写清它是编译器不变量而非 caller 可触发的 misuse；
`tests/resume-after-done-setrt.zig` 钉 `@setRuntimeSafety` 对该 guard 不生效。

未跑的面：`run-shape.sh`、`-OReleaseFast`／`-OReleaseSmall` 全量、`gates/sweep.sh`、
`probe-zfn-debug.sh`、`run-bug.sh`、`run-probe.sh`、帧字节与放置仪器，以及按需的
`check-c-opt-flags.sh`。本主题不改变帧版式与放置计数；这些模式的最近读数在指纹
`07f25890`／`4cabff5e`，用 git 历史查。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
