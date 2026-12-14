# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### zfn 扁平化丢失 `CondBr` 的 coverage point

**优先级：待评估。** `@branchHint` 本体不丢；本条只涉及 `-ffuzz`/sancov 的 coverage point。

**当前状态：** `Air.CondBr.BranchHints` 除 `.true`/`.false` 外还带 `then_cov`/`else_cov`，这两个 coverage point 也是 Sema 附着在源 `CondBr` 上的判决；`Emitter.emitCondBrArm` 只把两个 branch hint 写进 `Air.ZCondBr.BranchHints`，而 `ZCondBr` 没有 coverage 字段。普通 fn 的 `airCondBr` 在 `genBodyDebugScope(..., then_cov/else_cov)` 里发 counter 与 pc；zfn 没有对应发射点。无测试。

**机理：** `CoveragePoint.poi` 的发射会在目标 block 入口读 fuzz counter，并为 sancov 取一个 pc（普通 `cond_br` 的 arm block 或 entry block 地址）。扁平化后目标变成 `z_label`，当前 `airZCondBr`/`airZLabel` 不记录也不发射 coverage point，所以 zfn 的 `if`/`cond_br` 在 `-ffuzz` 下丢失分支覆盖。`z_switch_br` 没有 coverage 字段；本条只针对 `CondBr`。

**取舍：** 可以给 `ZCondBr` 增加 `then_cov`/`else_cov`，在 `airZCondBr` 把 coverage 记到目标 label，`airZLabel` 在块入口发射与 `genBody` 相同的 fuzz 片段；但 sancov 的 pc 会用 `blockaddress`，而 zfn 路径目前刻意避免 `blockaddress`/`indirectbr` 以保留内联（`check-dispatch-shape` 也检查这一点）。因此要么只在 `-ffuzz` 下接受该构造并调整门，要么明确记录 zfn 不支持 coverage。

**验收：** 若补上，`-ffuzz` 下 zfn 的 `if` 应与普通对照产生同量的 counter/pc，且 `check-branch-hint`/`check-dispatch-shape` 的边界同步更新；若不支持，把边界写进 `z-spec.md` 并用门或测试固定，避免以后被误认为已保留。

### `@bitCast` 对元素无布局的数组漏拒，comptime 值触发编译器断言

**优先级：稍低（上游既有 bug，不是本 fork 引入）；修法明确，但不排在 fork 自身回归之前。**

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

**优先级：稍低（上游既有 bug，不是本 pass 引入）；先按上游形状修，不为它改测试期望。**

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

### no-crossing 用户参数经统一 `params` 指针走 stack 传参（减少每层 `frame.params` 落盘）

**主题：`frame.params` 优化面。** 本条与已落地的 `zcall` 站点内联（`z-spec.md` §5.2；当前纯尾判据）互补：
内联改的是**层数**（被内联体的传参路径整体消失）；本条改的是**每层里哪些参数还占 `frame.params` 槽**，
并让所有 zfn 的机器签名恒定为四个指针参数。

**术语：** `no-crossing` 指一个用户参数**只在 callee 的首次 drive 内被消费**（静态判据：以它的
`.arg` 定义为源，每一个 reader 与它之间都没有挂起点跨越，`SuspendCrossing.none`）。判据是**流程上的
切分**，不是文本位置：读在源码里写得早、却被循环回边重执行时，它仍跨了挂起点，不能进这一档。

事实用 `ParamPassing = enum { no_route, stack_arg, frame_arg }` 发布（与 `AllocStorage.decidePlacement`
同形，决策函数 `ParamPassing.decide`），表名 `zcu.zfn_param_passing`（func 实例 → 每参数一档，与
`zfn_frame_types` 同批发布）——三态枚举不另立取反布尔。三档都是**传递路径**名：`stack_arg` 打包进
callee 发布的 tuple，经统一 ABI 参数 `params` 传入；`frame_arg` 走 `frame.params` 的一个槽（槽本身仍叫
param slot，`_slot` 继续只表示版式单元）；`no_route` 是单值参数，不占任何传递路径（同今天的
`paramNeedsSlot == false`）。`params` 是第四 ABI 参数的形参名，与 `task`／`frame`／`result` 同风格；
callee 侧单个参数叫 `stack_param`，调用侧实参可叫 `stack_arg`；打包与共享存储的类型叫 `StackParams`。
`stack` 指 `params` 指向的 per-drive entry-zone 栈 tuple，不是调用约定溢到调用栈上的 ABI 实参。
不叫“通道”（那个词在 `FailureChannel` 里已归失败报告）。

**现状：** 未实现。lowered zfn 的机器签名现为 `(task, frame, result)`，用户实参只有帧这一条传参路径
（`z-spec.md` §3.1「隐藏参数的存储契约」），所以每层 `zcall` 都把 callee 的每个占槽实参 store 进
`children.c{k}.params`，callee 序言再按槽 load 回来（`CallSite.appendUserParamStores`、
`TypeFacts.paramNeedsSlot`）。这份副本是跨 drive 恢复的持久状态，lower 侧消不掉。

**方案：统一四参 ABI + 单个 tuple 指针。**

- **统一机器签名：** 所有 zfn（root 与非 root）的 lowered 机器签名恒为四个隐藏 ABI 参数
  `(task, frame, result, params)`；`params` 是 `?*const anyopaque` 擦除类型（可空指针），与另外三参
  同一风格。callee 在入口按自己发布的 tuple 类型把它 bitcast 成 `?*const Tuple` 后取字段。
  所有 zfn 的擦除入口同形，`TaskHead.entry` 固定四参；不需要 `callconv(.zroot)` 或任何声明处角色
  标记，`@spawn` 只剩现有 UserRet == Result 的校验。root 自己的 no-crossing 参数也走 `params` 路径
  （`@spawn` 首驱组 tuple 传给 head 的擦除四参入口）。
- **callee 发布的事实**（与 `zfn_frame_types` 同批、同一时刻可读）：每参数的 `ParamPassing`，以及
  `StackParams` tuple 类型／`stack_param` 字段表（按声明顺序，字段类型就是各参数声明类型）。按 func 实例发布，
  泛型不同实例的读集可以不同。
- **first drive（`zcall` setup 与 `@spawn` 首驱）：** 按 callee 发布的 passing fact：`frame_arg` 写进
  子帧／root 帧的 `frame.params` 槽（槽位游标跳过 `stack_arg` 与 `no_route`）；`stack_arg` 打包进
  tuple（按声明顺序），把 tuple 指针作为 `params` 传入。tuple 的存储分两条路径，都是 per-drive 栈局部、
  不进帧：
  - **zcall：** 必然在 zfn body 内，所以在 zfn 的 entry-zone 放**一个**共享 `StackParams` 存储槽
    （per-drive alloca）；**size 与 align 分别取最大值**：`abiSize` 取所有 `zcall` 站点非空 tuple 的
    最大者，`abiAlignment` 也独立取最大者——最大的 size 不一定带最大的 align，两者可以来自不同的
    站点 tuple。这正是 `SlotLayout.ChildSlot.init` 的做法（`widerChildFrameType` 单独选最大 size，
    `alignment` 再对所有候选取 max，槽的落位由 `requireSlotAlign` 保证该对齐 floor），只是搬到了栈上。
    因此栈 alloca 的指针类型必须显式带上这个最大对齐，不能只沿用“最大 size 那个 tuple”的自然对齐。
    每个站点 setup 把槽地址 bitcast 成自己的 `?*const Tuple` 并写字段；空 tuple 站点直接传 `null`，
    不碰这个槽。同一次 drive 内各站点顺序执行，一个站点的 tuple 只活到其 callee entry 段读完（callee
    首个挂起点之前），生命期不重叠；递归调用是新栈帧自己的 alloca，不共享调用者的槽。
  - **`@spawn`：** 展开是就地插入的一段 drive 序列，可以出现在普通函数或 zfn，既不能依赖也不能干涉
    宿主函数的帧／栈布局；因此每个 spawn 站点自持一个普通栈 `.alloc`（per-drive 栈局部）装自己的
    tuple，不同 spawn 站点不复用。落实现有 emitter 的一处接线：zfn 的 emitter 只把 `layout.alloc_stack`
    里的 `.alloc` 铺进 emitted body，而 spawn 展开在 layout 发布之后；这个 pass 生成的 `.alloc` 必须被
    登记为栈局部（不能只插进 AIR 就指望被发射），普通函数的 body 则天然按普通 AIR 走。
  - **两个 entry-zone 槽的边界：** `zcall` 传参面最多需要两个 per-drive 槽：共享 `StackParams`
    union（最大 tuple 的 size／align）与 `params` 指针槽（一个可空指针对齐的字）。它们只在至少一个
    `zcall` 站点有非空 `stack_arg` tuple 时存在；没有这样的站点（无 `zcall`、或全部是空 tuple）
    时两者都不建，`params` 恒传 null。若该 zfn 里还有 `@spawn` 站点，那些站点按上一条各自额外占一个
    自持的栈 `.alloc`，与这两个 zcall 槽不复用。
- **空 tuple：** 没有 `stack_arg`（全是 `frame_arg` 或没有 user params）时，first call 也传 `null`，
  不建 tuple、不建指针槽；`params` 两条路径都是 `null` 常量。
- **resume／cancel：** `params` 恒传 `null`。不重跑 setup，续体只从 `task`／`frame`／`result` 与自己的帧
  恢复；`params` 指向的 tuple 只在首驱 callee 的 entry 段被读，而 no-crossing 判据保证这些读都在
  callee 的第一个挂起点之前，指针无需跨挂起存活。`@resume`／`@cancel` 的擦除调用签名为四参，最后
  一个恒传 null。
- **callee 参数读回：** `stack_arg` 参数的读者不再从帧槽取，而是走 `params` tuple 字段——但**不强制
  在 callee 序言把每个参数一次全 load**。tuple 字段的 load 走现有的槽 load 通用引擎
  （`SlotLoads`：按读者分组、循环内提升到容器 preheader、条件分支臂合并、同段多读共享一条 load），
  所以 `if` 臂里的读者只在臂内 load，循环里的读者按内层 preheader 的可行性决定 load 位置，多个读者
  可以共用一条。与普通帧参数唯一的区别是**可用性范围**：tuple 只在首驱、第一个挂起点之前的段里
  有效，resume 时 `params` 为 `null`、tuple 存储不在；因此不能使用 `insertSlotLoads` 的
  `at_entry = true` entry 回退（那条 load 落在 entry dispatch 之前的序言里、每个 drive 都会跑，
  resume 会解引用 `null`）。走 `groupReaders`／`installGroupedLoads` 这条不生成 entry load 的路径
  （或把 `SlotAvailability` 扩成“仅首段可用”的显式种类），preheader 被拒时保留在读者锚点即可，正确性
  不受影响。字段指针的派生也不能在 resume 路径上对 `null` 做带 `inbounds` 的偏移解引用。
  `frame_arg` 参数照旧从 `frame.params` 槽取。`.arg` 仍按占槽参数序列生成；`assertParamSlotSequence`／
  `assertPrologueSlotsWritten` 的槽计数改为只覆盖 `frame_arg`，并另查 `stack_arg` 的 tuple 字段覆盖。
- **调试信息：** 用户参数的传参方式变了，debug home 也要分两档：`frame_arg` 参数继续用
  `dbg_param_ptr` 指向 `frame.params` 槽（跨挂起有效，行为不变）；`stack_arg` 参数没有持久帧槽，
  **不能**沿用指向 tuple 字段的 `dbg_param_ptr`——tuple 只在首驱存在，resume 时 `params` 为 `null`，
  挂起帧上的调试器按该位置表达式解引用会读 `null`／失效内存。`stack_arg` 参数要么只在首驱段提供
  位置（entry 段的 `dbg.value`／字段值），要么在首次挂起后报告为不可用（dropped／optimized-out），
  绝不能生成 resume 后会解引用 `null` 的位置。源码 `DISubroutineType` 仍只列用户参数；隐藏 ABI 四参
  不成为 formal parameter，第四个 `params` 按 hidden 局部量处理或明确不进 debug 记录（现有 hidden
  三参的 `z_task`/`z_frame`/`z_result` 组与其后缀规则一并复核）。同批更新
  `2026-12-05-zfn-debug-info.md`、`maintenance.md` 的调试条目、`check-zfn-debug-info` 两门、
  `tests/zfn-debug-vars.zig`／`zfn-debug-shadow.zig` 与 `probe-zfn-debug.sh`：现有 `worker(a,b)` 的
  `a`/`b` 在 no-crossing 判据下会变成 `stack_arg`，测试要按“首驱后不可用”的新语义改钉，并补一个
  跨挂起读取的 `frame_arg` 参数对照（仍须 gdb 可读）。

**每站点只发一条 `.call`：** 扁平化后的 AIR 没有 LLVM IR 的 phi／block argument，分支不携带值
（`Air.ZBr = ZLabel = { id }`），跨 label 的值必须经过 storage。因此不为 setup 与 resume 各发一条 call
（两条 call 会重复 DriveStatus 检查，且给 LLVM 两个内联点，容易造成代码膨胀），而是：

- 每个 zfn 函数只放**一个** per-drive entry-zone stack 槽（alloca），存擦除的 `?*const anyopaque`；
  所有 `zcall` 站点共用它（每个站点进入前都写、离开后不再读，互不干扰）。槽的类型是单指针，所以与站点
  的 tuple 类型无关；站点在 store／load 处把具体 `?*const Tuple` 与擦除指针 cast 即可。
- 每个站点：setup 路径把 tuple 指针 store 进该槽（空 tuple 写 null）；resume 续体路径先 store null
  再进入同一 merge label；merge 处 load 一次，发**唯一一条**
  `call callee(task, frame, &result, params)`，随后只发一次 DriveStatus 比较与分支。
- 优化后的 LLVM 里该槽是非逃逸的局部 alloca，mem2reg/SROA 会把它折成汇合点的 phi／select，优化档案
  没有额外内存访问；Debug／未优化下每执行站点一次 store + 一次 load。tuple 本身的 entry-zone 栈存储
  仍是 per-drive、不进帧；resume 路径的执行开销不随参数个数增长（只多一个恒为 null 的四参实参）。
- 空 tuple 时连这个槽也省掉：`params` 恒 null，单条 call 直接用 null 常量。

**收益与验收：** no-crossing 参数不再占 `frame.params` 槽（帧字节的 `params` 组下降），每次 resume 的
ABI 实参恒定四个指针（不会像“每参数一个 ABI 实参槽”那样随参数数占寄存器／参数栈）；统一四参入口让
spawn 首次驱动、`zcall` 首次驱动与 resume/cancel 共用同一形态，不再有 root 特殊标记。首驱仍需把
`stack_arg` 字段打包进 tuple（N 条 store），这是 caller 侧省不掉的值传递成本；callee 侧的 tuple
字段 load 走通用槽 load 引擎按读者位置放置（不是固定 N 条 entry load，最多按读者组数计，可共享），
换来的仍是这些参数不再成为持久帧槽、不再出现在每次 resume 的形参表里；单条 call 也让 LLVM 只有一个
可内联点。
在整型实参寄存器 ≥5 的 ABI（x86_64 SysV、AArch64 等）上，即使叠上 error tracing 的前导 trace 指针，
五个指针形参仍全走寄存器；寄存器更少的 ABI 按自己的规则溢到栈，签名形状不变。

落地前先给出普查读数（多少参数是 no-crossing、能省多少 `params` 槽），用 `frame-bytes` 的 `params` 组
与 `param-crossing:`（或 `param-load` 改口径后的读数）；动机器签名前必须有 `z-spec.md` §3.1／§4／§5.1／
§5.2 的条文改写、`tests/` 正例与 `tests-reject/` 改钉清单。**钉子必须包含：**

- setup 路径的 `stack_arg` 真值能到 callee（非空 tuple 解包后字段顺序与类型正确）；
- 续体路径的 `params` 是 null（IR 门或探针钉住两前驱汇合后的实参；resume 若误传 stale 指针是静默错值，
  运行用例要覆盖 callee 在挂起前读参数、挂起后继续执行且不读 tuple）；
- 空 tuple（无 `stack_arg`）两条路径都传 null；
- 跨挂起读的参数仍走 `frame.params`（`@yield` 后读、循环回边里的 `zcall` 后读）且恢复后值正确；
- `stack_arg` 的 tuple 字段 load 复用 `SlotLoads` 的放置：读者在 `if` 臂里时 load 落在臂内、循环内
  读者按 preheader 可行性放在 preheader 或读者锚点、同段多读共享一条；且 gate 断言 `stack_arg` load
  没有 `.entry` 锚点（不落在 entry dispatch 之前的序言里），resume 路径不会执行对 `null` 的字段读；
- `&a` 负向对照：地址逃逸进跨挂起使用仍按原规则提升 `a`，与 `params` 路径是两条独立判据；
- root 的 no-crossing 参数经 `@spawn` 首驱传入；`TaskHead.entry` 四参校验与 `TaskSpawn`／`TaskDrive`
  的 resume/cancel null 路径；
- 单 `.call` 形状门：每个站点只有一条 `.call`／一次 DriveStatus 检查，且 setup 真实实参与 resume
  null 共享它（可与 `check-param-load.py`／`check-zcall-tail-cancel.py` 同族读 pre-opt IR）；
- `check-zfn-abi-attrs.py` 的尾部参数识别从“三参”改“四参”；`param-load` 与 `check-param-load.py` 计数
  口径同步。
- debug info：`frame_arg` 跨挂起参数仍能在挂起帧里被 gdb 读出（`dbg_param_ptr` 指帧槽）；`stack_arg`
  参数不生成 resume 后会解引用 `null` 的位置表达式，首驱后按不可用处理，debug 门／探针与两份 debug
  语料同批按此口径改钉。

**LLVM 优化面验收（待实测，按 `conventions.md` §4.1 用 `-femit-llvm-ir` 读优化后模块）：**

- 在 `-OReleaseFast`（及里程碑的 ReleaseSmall）下，共享 `params` 指针槽对应的非逃逸 alloca 与它的
  store/load 被 mem2reg/SROA 物理消除：模块里不再出现该槽的 alloca 或对它的 load/store，setup 路径
  的值折成 `&union`（或常量地址），resume 路径折成 `null` 实参；Debug 预优化 IR 里该槽仍在。
- 该结论要由一条读优化面 IR 的钉子／门固定（形如 `check-param-load.py` 的 pre-opt 读者之外，另挂
  优化面检查），并配一个含内联与不内联两个 callee 形状的用例：不内联时只有一个 call site、实参是
  寄存器值；内联时 callee body 只有一份（单 call 点），不出现两份内联体。
- 同时记录 setup 路径的 tuple 打包 store 与 callee entry 的字段 load 在优化面是否减少（例如内联后
  被常量传播／SROA 消掉），作为“内存轴收益”的实际读数；若指针槽未被提升，先查是否引入了槽地址逃逸
  （bitcast 后传 helper、把槽地址传进 call 等），不能直接改验收口径。

**内部不变量审计：“lowered zfn 的 LLVM 机器签名”仍只有一个所有者。** 今天的假设是“隐藏三参，用户参数
全被窄化掉”；新方案是“隐藏四参，用户参数仍全部不在机器原型里”。`Type.zAbiHiddenStart(is_zfn, count) =
count - z_hidden_param_count` 的隐藏数量从 3 变 4，自身仍是唯一窄化点。约束：

1. **隐藏参数恒尾随**：`params` 作为第四个隐藏参数跟在 `task`／`frame`／`result` 之后（源码 `param_types`
   末尾与 AIR `.arg` 序列末尾都是这四参）；绝不把它塞进用户参数前缀或用户可见参数表。
2. **类型不变的部分**：`fn_info.param_types` 仍是“用户参数 + 四个隐藏参数”，`@typeInfo(@TypeOf(f))`
   的反射面按 spec 更新为四个无名隐藏参数（前三个后接 `?*const anyopaque`）；`isZFn` 判别位、
   `@TypeOf` 的用户参数列表不变。所有 `len - 3` 算术改成 `len - z_hidden_param_count`（4）。
3. **逐处对照：**

| 位置 | 现状 | 改动 |
|---|---|---|
| `iterateParamTypes` | 从 `hidden_start` 起步，丢弃全部用户参数 | 仍丢弃全部用户参数；隐藏四参（task/frame/result/params）全部保留为真实机器形参 |
| `FuncGen.airArg` | 前导用户参数 → 造 `undef`；隐藏三参 → 真 LLVM 实参 | 用户参数仍 `undef`；隐藏四参取真实 LLVM 实参（`params` 为第四个） |
| 发出的 call 实参 | `(task, frame, result)` | `(task, frame, result, params)`；`Emitter.emitChildCall`／`TaskSpawn`／`TaskDrive` 同改；resume/cancel 传 null，spawn/zcall setup 传 tuple 指针 |
| `z_hidden_llvm_args[]` 与 `assert(count == 3)` | 采集隐藏三参 | 采集隐藏四参，`assert(count == 4)`；ABI 属性脚本改从尾部取四参 |
| `addZfnHiddenParamAttrs`／`assertHiddenRegionsStayTyped` | 接受三个区间 | `params` 不指向隐藏三区（它是 caller 栈上 tuple，不声明隐藏区间对齐／长度属性）；三区间断言不变 |
| DWARF subroutine type / 用户参数 debug home | 源码签名只列用户参数，隐藏三参作为局部变量；用户参数都用 `dbg_param_ptr` 指帧槽 | 源码签名不变；隐藏四参（含 `params`）作为局部变量；`frame_arg` 仍 `dbg_param_ptr`，`stack_arg` 只做首驱段 home 或显示不可用（不得在 resume 后解引用 `null`）；`2026-12-05-zfn-debug-info.md`、`check-zfn-debug-info*`、debug 语料同批复核 |
| `work/gates/check-zfn-abi-attrs.py` | 按“参数表 == 隐藏三参 (+trace)”识别 zfn | 改成“参数表以隐藏四参结尾（或取尾部四参 + 可选 trace）” |
| `TaskHead.entry` 四参校验、`@Task()` 唯一性 | 硬校验三参 | 硬校验四参（`*const fn (*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque) DriveStatus`）；`@Task()` 仍是单一类型 |
| `zcall`/`@spawn` 前端 arity、尾随 undef 算术 | 用 `zAbiHiddenStart` 的 `-3` | 自动跟随 `z_hidden_param_count = 4`；逐处核对 `AstGen.z_hidden_param_count` 的消费者 |
| `frame.params` 槽／`paramSlotFieldAt`／`assertPrologueSlotsWritten` | 每个占槽参数一个槽 | 只给 `frame_arg` 一个槽；`stack_arg`／`no_route` 跳过游标；槽计数断言只覆盖 `frame_arg` |
| `CallSite.appendUserParamStores` | 写全部占槽参数 | 只写 `frame_arg`；`stack_arg` 走 tuple 打包（新 helper，与 store 同一站点顺序） |
| `BodyPrologue` 参数读 | 每个 `.arg` 从帧槽 load | `stack_arg` 走 `SlotLoads` 从 `params` tuple 字段 load（无 entry 回退，按读者锚点／preheader／分支放置）；`frame_arg` 照旧；`.arg` 顺序按占槽参数保持 |
| `TaskSpawn` 首驱 | 写 root 帧 params 槽后调三参 entry | 写 `frame_arg` 槽、打包 root 的 `stack_arg` tuple，调四参 entry（空 tuple 传 null） |
| `TaskDrive` resume/cancel | 调三参 entry | 调四参 entry，`params` 传 null |

**实现顺序（每步可独立验证，避免混入内联）：**

1. **只读发布 `ParamPassing` + tuple 类型**：用现成的 `SuspendCrossing` 算每个 `.arg` 的读集 → 填
   `ParamPassing` 与 tuple 类型 → 与 `zfn_frame_types` 同批发布 → 加 `param-crossing: func=… def=…
   crossing=… passing=…` 日志与计数门（同时断言 `crossing=none ⇒ passing=stack_arg`，`no_route` 除外）。
   此刻所有占槽参数仍按 `frame_arg` 发射，功能零变化；这就是普查读数，也是回退点。
2. **统一四参 ABI 管道（params 恒传 null）**：`z_hidden_param_count` 3→4、类型与 AIR `.arg` 加第四个
   隐藏参数、`iterateParamTypes`/`airArg`/`TaskHead.entry`/`TaskSpawn`/`TaskDrive`/ABI 属性门/调试信息
   跟改；所有调用传 `null_params`，prologue 仍从 `frame.params` 读全部参数。行为不变，只是签名恒定为
   四参；这一步把 ABI 改动与 `params` 真实使用分开。
3. **启用 `stack_arg` 路径**：`frame.params` 槽游标与 `appendUserParamStores` 只覆盖 `frame_arg`；
   `CallSite` 在 zfn entry-zone 汇总共享 `StackParams` 槽并按站点打包 tuple，`TaskSpawn` 为每个 spawn
   站点发自己的栈 `.alloc` 并登记让 emitter 铺下；`BodyPrologue` 的 `stack_arg` 读 tuple 字段；
   `Emitter.emitChildCall` 落地共享指针槽与单条 `.call`（setup 写 tuple 指针／resume 续体写 null／merge
   load 一次）。空 tuple 走恒 null 捷径。此步**不要**混进内联。
4. **验收与钉子**：按上面“收益与验收”的钉子清单取 `frame-bytes` 的 `params`／`child` 组与
   `param-crossing`／`param-load` 读数，跑全量 `run-tests`、`run-reject`、`run-unit`、`gates`，并补
   ReleaseFast/ReleaseSmall 的定向用例；`check-param-load.py`、`check-zfn-abi-attrs.py`、debug-info 门与
   spec 条文同批。

### 内联体的尾 `zcall` 穿过 inline merge 省略 cancel guard

**判据与取消语义见 `z-spec.md` §5.2／§5.5 及 `2026-12-08-zcall-site-inline.md` §5.2；本条只是
lowering 的保守漏省，不改变源码判据。**

**优先级：低（纯 lowering 的漏省；不影响正确性，排在 `frame.params` 与 loop switch 两条候选之后）。**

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

1. 内层站点的结果读者是到 inline merge 的 `br`。按 `collectCallResults` 的单读者规则，它落
   `CallResultTarget.value_container`；`callTailShape` 对 `.value_container` 直接返回 null，所以
   `collectCallTails` 在第一道门就跳过。这里是内联 merge 的值容器，不是普通 block/loop 的容器；
   把 `.value_container` 一律放开会把所有容器尾都变成候选，不能这么做。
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
   `callTailShape` 只在 `value_container` 的容器等于该站点的 owner、且父 continuation 通过下面的
   递归检查时返回它；普通 `.value_container` 仍然 null。这样 `targetAcceptsCalleeResult` 的类型
   检查、`store_filled` 等既有语义不变，只是把“内联 merge 的值容器”从拒绝面里开一个口。
3. **把 continuation 检查改成携带“当前值”的递归**，而不是只扫描一个 body：
   - 从站点之后扫当前 body；允许不落代码的记录；
   - 若遇到终止成员 `br`，且目标是当前 body 的 inline owner，则在父 body 中从 owner 之后
     继续扫，携带 owner 这个值；
   - 父 body 只接受 `ret`/`ret_safe`（操作数正是携带的值），或下一个 inline-merge `br`（继续递归）；
     遇到 store、call、算术、结果读、普通容器、`z_yield`、`z_call`、cleanup 等一律拒绝；
   - `br` 必须是该 body 的终止成员；用 body 嵌套深度/访问集防环（body tree 本身 parent-first，
     深度有上限）。
4. **保留既有 veto**：站点有 cleanup child 时 `collectCallTails` 仍然直接跳过；内层站点自己的
   `callTailShape` 仍必须成立（例如 `store_then_ret_load` 的 store 仍要 `store_filled`）。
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
- 反例必须保留：普通 `.value_container`（loop/block 容器）、父 continuation 有 caller-authored 指令、内层站点
  有 cleanup、`br` 不是终止成员，都不能省 guard。

**取舍：** 收益是每个嵌套尾站点少一次 `canceling` load 与一条条件分支，不减少帧、参数或调用层数；
实现要在 `PlanTables` 里加一条跨 body 的受限递归与一个 `CallTailShape` 变体，复杂度高于一条
`br` 分支。重开判据：真实语料出现“内联 compositor 的尾站点”且 IR/尺寸读数值得，或以后把
`CallTailShape` 扩成跨 body 的尾证书；否则保持保守，guard 不影响正确性。

### loop switch re-dispatch 的直接分发（候选）

**优先级：稍低（低于 `frame.params` 两条候选）。** 收益只在 loop switch 的 `continue` 重派发路径；先保留现有 `store_filled`／零位捷径。

**现状：** zfn 的 loop switch 头部用 `z_switch_br` 做初始分发；`continue` 对应的源
`switch_dispatch` 由 `Emitter.emitSwitchDispatch` 改写成 store 下一个操作数 + `z_br` 到 head，
head 从槽位 load 后重新派发。两条优化已经实现，必须保留：
- `store_filled`：callee 已把结果写进槽位，store 跳过，只发 `z_br` head；
- 零位操作数：无槽位，无 store，也无 head load/比较；只发 `z_br` head，head 只有 fold 的
  `z_br`（或零 case 的 else `z_br`）。

普通函数的 `switch_dispatch` 走 codegen 的 `airSwitchDispatch`/`lowerSwitchDispatch`，已经有 direct
dispatch：comptime 已知目标直接 `br`、jump table、`switch` 到 case blocks；z pass 目前没有用这条路径。

**候选（未实现）：** 把 `switch_dispatch` 的 `store + z_br` 回 head 改成在 dispatch 点直接发
`z_switch_br`：
- 非 `store_filled`：store 下一个操作数到槽位，用操作数（或从槽位 load）做 `z_switch_br` 的 operand；
- `store_filled`：不 store，从槽位 load 出 dispatch 值，做 `z_switch_br`；
- 零位/零 case/folded：保持 `z_br` head（或 folded case 的 `z_br`），不生成 switch，也不 load/比较；
- `switch_dispatch_info` 以 dispatch 点的 `z_switch_br` 为键，复用 `lowerSwitchDispatch`/jump table/权重；
- case 标签直接是 case body 的 `z_label`，去掉 `Case` trampoline；cold 标记落在 case body。

**不做什么：** 非 zfn body 只展开 `@spawn`/`@resume`/`@cancel`，其余 AIR 原地保留；不改普通函数的
`airSwitchDispatch`/`lowerSwitchDispatch`；不把 `switch_dispatch` 从 `Air.Inst.Tag` 删除（普通函数仍
用）；不把 zfn 的 switch 改成 `z_cond_br` 比较链（硬约束）；不移除 `store_filled`/零位操作数的现有
优化。

**验收：** `store_filled`（无 store、有 head load）/零位（无 slot/store/load/比较）路径的现有测试/
门继续绿；direct re-dispatch 的 LLVM IR 是
`switch`/jump table，不是比较链；cold marker 在 case body 的 `z_label`；`run-tests`/`run-reject`/
`run-unit`/`gates` 全绿；帧版式/行为不变。

## 2. 当前水线（唯一基准）

指纹 `648abec712ab77315ccb0ebeccf986237069476438d6976b8fb1f885514c4710`（`build/stage3/.source-stamp`，取自二进制 `zig version` 的 `+co.` 之后；`build.zig` 的 `sourceFingerprint` 现算，内容指纹，跨机可比）。
本水线（2026-12-14 站点→`ret` 区间改取全局指令位点 + 嵌套 return / 站点后 defer 的别名钉子 + 指纹查询的 cache 角色与 stamp 校验；下列读数在 `648abec7` 上重取，与 `1ce71c1f` 同值——两代只差 `AstGen.zig` 的一处注释）：
`z_call`／`z_field_call` 的 payload 携带 `inline_candidate`；AstGen 在 `fnDeclInner` 收尾时把当前
纯尾形状判决写进站点，Sema 在 `zirZCall`／`zirZFieldCall` 读出后叠加 callee/类型条件。没有
`FnInfo` 的函数级 bit，也没有 Sema 的 body 级镜像。判据的**位置**半边是
`AstGen.zTailIntervalIsBookkeeping`：站点实参前缀之后到最终 `ret` 的全局指令位点之间只允许簿记，
所以 `const r = zcall f(); observed = r; return r;` 这类常量别名不再被当成纯尾（它的 `ret`
操作数与站点是同一个 ref，但区间里的 store 是 caller-authored 指令）。`TagSets.body_host =
body_container ∪ {z_call}` 是 body 走查的集合；`z_call` 继续留在 `body_container` 之外（没有普通
join），也继续是 suspend point 与 non-register。`InstView.childBodies` 解码 `z_call` 的 cleanup
slot，`BodyTree` 在正常 walk 中登记 `cleanup_body`，`InstLoc.singleBodyWindow` 统一读写，
`EmissionOrder` 在站点后递归，`SuspensionGraph` 建 `z_call -> cleanup entry` 的真实 cancel edge，
`Emitter.emitZCall` 在 guard 后 splice。`SlotLoads` 只保留普通 proof/domain 与锚点，cleanup
reader 走普通 `groupByBody`/`preheaderFor`/merge；graph 的 `fillCutRows` 与
`closeResumeReachable` 从挂起点的全部 successor（不只 `resume_of`）播种，使站点前的定义与
cleanup reader 判 crossing。门的两处结构化：`body-containers` 要求 `TagSets.isSwitchTag` 是某个
分支的**条件**且该分支展开臂（不再是文本命中），`tag-placement` 要求每个 tag 集都有唯一性钉子
（`assertUnique` 或作为 `assertSubset` 的 subset）。判据、取舍与每颗钉子的读数变化见
`docs/discussions/2026-12-13-cleanup-child-body.md` 与
`docs/discussions/2026-12-08-zcall-site-inline.md`。

cleanup 体内的用户 `alloc` 走普通 `forwardAllocLoads`：单 store、两条以上直接 load、同一 segment
的干净区间时，store 之后的第一条 load 存活并服务其余读；`defer` body 的两份副本（正常返回路径与
cancel clone）各自判定，`tests/cancel-cleanup-alloc-two-reads.zig` 在两路上钉住 cleanup 读到的值，
门 `alloc-load` 的 `copies` 列要求两份副本各自一条 load。跨站点的形状仍被 `anchorReachesInSegment`
拒绝（store 在站点前、load 在 cleanup 里不在同一 segment）。

- 编译器：`./work/build.sh --full` **BUILD OK**，stage3 **ReleaseSafe**（安全检查全开、panic 文本、
  完整调试符号；`build.sh` 另传 `-DZIG_STAGE3_DEV_DIAGNOSTICS=on`（CMakeLists 翻译成
  `-Dlog -Ddebug-extensions`，单独设 optimize 不会隐式带上），`src/main.zig` 的 `log_level` 与
  分配器把 ReleaseSafe 划到开发档）。全量 **13 分 18 秒**（stage3 自举 9 分钟）；改一个文件后的
  增量 **9 分 15 秒**，同内容回退后 **17 秒**。切换前 Debug stage3 的增量为 5 分 12 秒：构建慢
  约 1.8 倍，换来下面各项快 3–15 倍。旧编译器只留在 `work/tmp/` 做过 A/B，不入库。
- 输出一致性：同一批用例由 Debug 版与 ReleaseSafe 版编译器各编一次，`-fstrip` 下整份产物逐字节
  相同；带调试信息时 `.text` 与 pre-opt IR 逐字节相同（差异只有 DIFile 里编译器自身的 lib 路径
  与 `builtin.zig` 的缓存 hash 目录）。
- Debug 全量：`./work/run-tests.sh` **826/826 PASS**（34–42 s，两次读数）；`./work/run-reject.sh`
  **150/150 REJECT**（13–14 s）；`./work/run-unit.sh` **158/158 PASS**（44–45 s，其中约 31 s 是
  编译那个 Debug 测试模块）。
- 结构门：`./work/gates.sh` **pass=62 red=0 skip=0**（109–111 s；`zfn-debug-info` 按模式拆成正例与
  strip 两门，`mode-scope` 只留 release 判定，`glossary` 从 10.2 s 降到 2.4 s，`build-config` 新增
  dev 选项、安全模式、指纹单一实现、C 后端拒绝四条）。
- 形状编译：`./work/run-shape.sh` **156/156 PASS**（48–50 s）；`shape-matrix.py metrics` 合计
  **7132／10590／3512**（`frame_bytes`／`zfn_insts`／`zfn_blocks`，与上一水线相同）。
- 全量帧字节：`ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh`
  （256–258 s）⇒ **24,896 B**（826 例语料／794 例有帧／1,492 帧；四组 19,820 ＋ padding 5,076；均帧
  16.7 B）。较 `a09d14ab` 的 24,808 B 多 88 B／+5 帧，全部来自本轮新增的钉子（`alias_arm`、
  `arm_tail`、`alias_defer_tail`、`alias_errdefer_tail`、`defer_tail`）：两次读数之间编译器只改过注释
  （`1ce71c1f` → `648abec7`），同一编译器、把这些钉子换回旧语料复测，四组与合计仍是 24,808 B。
- Release 全量：`-OReleaseFast` **823/823 PASS**（115–119 s）、`-OReleaseSmall` **823/823 PASS**
  （49–52 s）
  （三例 `mode-scope: safety-only` 被排除，total 变小不静默）。
- 本指纹未重取的面：`gates/sweep.sh`、`probe-zfn-debug.sh`、`run-bug.sh`、`run-probe.sh`、
  `run-cross-targets.sh`，以及放置仪器的全量汇总（`slot-load-census.py`）。

适用范围：每条读数在它标注的指纹上测得；未跑的模式不隐含通过。内存与墙钟读数跨机不可比。
