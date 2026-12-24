# zfn 运行时调试信息：参数、局部与隐藏指针

> 按当前树维护。本文说明 zfn 调试信息的记录模型、home 规则、命名和边界；维护步骤在
> `docs/maintenance.md` §2，行为由 `tests/zfn-debug-vars.zig`、`tests/zfn-debug-shadow.zig`、
> `work/gates/check-zfn-debug-info.py` 与 `work/probe-zfn-debug.sh` 钉住。测量读数归
> `docs/perf-baseline.md` 与 `docs/open-issues.md` §2，不写回本文。
>
> 相关：`docs/discussions/2026-10-28-zfn-user-params-and-abi.md`（用户参数在帧与 stack tuple 里）、
> `2026-12-15-stack-param-passing.md`（`stack`／`frame` 传递分类，以及 stack 参数为何没有 formal 记录）、
> `2026-11-23-z-lowering-architecture.md`（帧版式与相位）、`2026-11-28-frame-noalias.md`
> （为什么帧指针不能靠 LLVM 优化代劳）、`src/codegen/llvm.zig` 的
> `airArg`／`airDbgVarPtr`／`airDbgVarVal`／`airDbgParamPtr`。

## 1. 问题与目标

zfn 的源码参数与局部在 lowering 后被扁平化：用户参数没有 LLVM 形参，多值参数按
`ZFnParamFact.PassingMode` 分 `frame`（帧槽）与 `stack`（首驱 `StackParams` tuple，经 `params` 指针传入）
两档，hidden `(task, frame, result, params)` 是四个擦除类型的 ABI 参数。上游按普通函数生成的
参数记录因此覆盖不到这些值；zfn 需要在**不改变运行时语义和代码布局**的前提下，把源码名和
home 补成 DWARF。

目标是在非 strip 构建（默认 Debug／ReleaseSafe／ReleaseFast）下，断在 zfn 的 yield 前后都能：

- `info args` 给出用户参数的源码名和值；`frame` 参数在每条 drive 可读，`stack` 参数在首驱
  挂起前可读、resume 后按 unavailable／optimized-out 处理（tuple 不跨挂起存活，不能伪造
  第二驱位置）；
- `info locals`／`p` 给出源码 `var`、`const` 的名和值；
- `p z_task`／`p z_frame` 给出隐藏指针（`z_task` 必做；`z_frame` 按位置尽力）；
- `bt` 链保持 `leaf <- compositor <- root <- driver`；
- 同一模块的普通函数仍能 `p` 参数（对照，证明不是全局 debug 回归）。

**取舍顺序（用户裁定 2026-12-05）**：运行时语义 > 帧布局、slot、load 与代码布局 > 调试信息
完整度。zfn 的目标是接近普通函数，但一条记录如果要求新的帧 slot、新的 load、新的存储（包括
Debug 下为值记录建 alloca）或改变机器码布局，就不做，丢弃或近似该记录并写入 `debug-drop`。
`mod.strip` 构建必须与加这套信息之前的 AIR、LLVM IR、机器码一致。

## 2. 记录模型与 home

调试记录是元数据：它不执行代码，但必须有一个在记录位置可用、且与源码变量对应的 **home**——
地址或值。home 决定 backend 用 `dbg.declare`（地址）还是 `dbg.value`（值）。

| 记录 | 来源 | home | 发射 |
|---|---|---|---|
| `dbg_var_ptr` | 源码 `var` 的存储 | 栈 alloca，或提升后的帧槽指针 | 原位置或 prologue；`dbg.declare` 地址 |
| `dbg_var_val` | 源码 `const` 的值 | 常量；值 load 的存储；spill slot；同段且已发射的 def | `dbg.value`，或改写为 `dbg_var_ptr` 后 `dbg.declare` |
| `dbg_param_ptr` | lowering 为 `frame` 档用户参数合成 | 参数帧槽指针 | prologue；formal parameter＋`dbg.value`＋`DW_OP_deref` |
| `dbg_var_val`（合成） | `stack` 档用户参数的首驱值记录 | 每个非 absorbed 组的字段 load | 各组首驱 anchor；`arg = 0` 的 local＋`dbg.value` |
| `dbg_arg_inline` | 内联函数参数 | 无（扁平发射器没有内联 scope） | 丢弃 |
| `dbg_var_val`（合成） | hidden `z_task`／`z_frame`／`z_result` | hidden arg 或 entry 的 typed 值 | prologue；`dbg.value` |
| `dbg_stmt`／`dbg_empty_stmt` | 行表 | 不适用 | 已发射 |

home 的唯一来源是**运行时本来就需要的存储或值**：

- `var` 的栈 alloca 或帧槽由真实 use 决定；记录只指向它。
- `const` 的值若来自 load，直接声明 load 的存储，不保留 load 结果；跨挂起的 def 若已有真实
  reader 迫使的 spill slot，声明该 slot。
- 同段、已发射的 SSA def 才用 `dbg.value`；否则丢弃。
- 被丢弃的记录计入 `debug-drop` 事件：`no-home`、`cross-suspend`、`cleanup-clone`、
  `no-param-pointer`、`no-name`。`dbg_arg_inline` 由 emitter 直接丢，不产生该事件。

**zfn 值记录不走 upstream 的 Debug 物化**：`airDbgVarVal` 在 Debug 模式为普通函数的值建
`alloca`＋`store`＋`dbg.declare`；zfn 一律用 `llvm.dbg.value`（by-ref/指针仍声明已有存储）。否则
一条值记录就会新增栈存储 slot，违反上面的 home 约束。普通函数保持 upstream 行为。

**记录不参与放置**：`TagSets.isDebugRecord` 把记录排除在读者集合之外；记录不迫使新的帧槽、spill
或 load，也不改变 `param-load`／`register-value-load`／`block-param-load` 等放置门的读数。
放置门是放置规则的规格；调试信息不能反过来移动放置。代价是“只被调试记录使用、又没有存储”的
变量看不到，这是明确边界。

## 3. 记录族规则

### 3.1 `var`：地址 home

- 栈 alloca 的记录留在源码声明处；它本来就不跨段，生命周期由同一段覆盖。
- 帧槽（promoted `alloc` 或参数槽）的记录在 prologue 追加**同一条 AIR 记录**，原位置只进
  `debug-dropped`。resume 从 continuation 进入，声明处的 location range 不覆盖第二次 drive；
  帧槽地址在每条 drive 都有效。不复制记录，不新增指令。
- `rewriteStorage` 已把 promoted `alloc` 的 use 改到帧槽指针（prologue 的 `struct_field_ptr`）；
  留在栈上的 `alloc` 仍是 alloca，由 `alloc_stack` 发射。
- backend 的 `airDbgVarPtr` 建 `debugLocalVar` 并 `dbg.declare` 地址。

### 3.2 `const`：值 home

按以下顺序取第一个可用 home：

1. **编译期常量**：`dbg.value`，无代码；记录在 prologue 追加。
2. **值是一条 load**：记录改写为 `dbg_var_ptr`，操作数改成 load 的指针。指针是栈 alloca 或帧槽
   地址；debugger 读到存储的当前值。指针是 prologue 材料时记录一并提升到 prologue。
3. **def 有 spill slot**：记录改写为 `dbg_var_ptr`，操作数用该 slot 的指针；记录提升到 prologue。
4. **def 是同段、已发射的值**：保留 `dbg_var_val`，backend 对 zfn 发 `llvm.dbg.value`；Debug
   也不建 alloca。
5. **其他**：丢弃并计 `debug-drop`；没有 home 的记录会变成悬空引用。

“已发射的值”按 tag＋位置判定，不靠猜测：常量、`.arg`（hidden 四者）、未被 forward 的 `.load`、
`isRegisterValue` 的指令、`alloc_stack` 里的 `.alloc`。容器结果、`ret_ptr`、被 forward 的 load、
被 spill 改写的 def 都不是直接值；后两者由规则 2/3 处理。

### 3.3 用户参数：`frame` 用 `dbg_param_ptr`，`stack` 用首驱值记录

用户参数不在 LLVM 机器签名里，但两档的可用 home 不同，所以记录形状也不同：

- **`frame` 参数**是帧槽里的值，每条 drive 都可从槽读；用 `DW_TAG_formal_parameter`
  才能让 `info args` 有名字。lowering 使用 AIR tag：

```text
dbg_param_ptr  data = pl_op { payload = name string, operand = *T slot pointer }
```

- `rewriteParamReaders` 记录每个 `frame` 运行参数槽的 `field_ptr`；有 reader 的参数复用该
  指针。没有 reader 的参数不新建 `struct_field_ptr`，跳过 formal record 并计 `debug-drop`
  （`no-param-pointer`）；典型是 `_ = param;` 或 Sema 已裁掉的死分支，运行时不可观察。debugger
  仍可按 frame 位置手工读槽。
- 名字取 ZIR 的 `getParamName(getParamBody(func)[arg.zir_param_index])`，经
  `Sema.appendAirString` 进入 AIR extra；槽序与 `user_param_insts` 一致，参数声明序即 formal
  parameter 序。
- backend 的 `airDbgParamPtr` 发 `debugParameter(name, file, scope, lbrace_line, childType,
  arg_no)` 加 `dbg.value(slot pointer, expression = DW_OP_deref)`。LLVM 会丢弃非 alloca 地址上的
  formal `dbg.declare`；`DW_OP_deref` 让 gdb 把参数读成槽里的值。`arg_no` 由 `airDbgParamPtr`
  沿 AIR 主 body 的 `.arg` 顺序（用 `zir_param_index` 对 ZIR `getParamName`）求 1-based 源码
  形参号，跳过 comptime 位与无运行期位形参；不能按记录发射顺序编号，否则夹着单值／stack 参数时
  DWARF 的 `arg` 序号会与源码形参错位。
- **`stack` 参数**没有持久帧槽，且 `params` 在 resume/cancel 路径为 null；若在序言生成指向 tuple
  字段的 `dbg_param_ptr`，位置表达式会在 resume 时解引用 null。LLVM 只收集入口块里的 formal
  `dbg.value`，非入口块的 formal 记录会被丢弃；因此 `BodyPrologue` 的 debug 记录阶段
  （`emitParamDebugRecords`，复用 `rewriteStackParamReaders` 登记的 anchor/load 表）在每个
  非 absorbed 组的字段 load 锚点各登记一条首驱值记录（`dbg_var_val`，`arg = 0` 的 local），与
  字段指针／load 同在整个前置片段里，不新增 slot、load 或存储。每条首驱读取路径都有记录覆盖；
  resume 续点不在这些 location range 内，gdb 报 unavailable／optimized-out。没有 reader 的参数
  同样没有记录。
- `lowerDebugType` 的 zfn 分支把**源码用户参数**放进 `DISubroutineType`，hidden 四参只作为
  local；否则 formal 的 `arg` 编号与机器实参错位，LLVM 会丢掉用户参数。comptime 形参用掩码
  跳过，不能对超界下标调用 `paramIsComptime`（`u5` 断言会在 ReleaseFast 外破坏分配器）。
- 无运行时参数的 zfn（只有 comptime 参数）没有槽，也就没有记录。

### 3.4 hidden `z_task`／`z_frame`／`z_result`

- **固定名**：三条记录使用 `z_task`、`z_frame`、`z_result`。三个名字都是 Zig／C／C++ 的合法
  标识符，gdb/lldb 可以直接 `p z_task`，不需要引号。用户仍可定义 `task`／`frame`／`result`，
  `p task` 是用户变量；隐藏指针不抢裸名。
- `z_task`：操作数是 hidden task `.arg`，AIR 类型是擦除的 `*anyopaque`。backend 把它的 debug
  类型重解释为真实 `*Task`；这是 DWARF 类型选择，不新增 AIR 指令、不占存储。`p *z_task` 可读
  `Task` 字段。**边界**：源码从不使用 `@task()` 时，LLVM 可能不给未使用实参保留 location，
  `p z_task` 报 `No symbol`；这是未使用实参边界，不新增 slot 或真实 use 去伪造。
- `z_frame`：操作数是 `frame_ptr_inst`，即 hidden frame arg 在 entry 的 `bitcast`，类型
  `*FrameTuple`。帧是匿名 tuple，字段按 slot 位置读：`0` 是 pc，`1..param_count` 是 `frame`
  档参数（`stack` 参数不在帧里），其后是 locals 与 child。当前只承诺 `p z_frame` 与
  `p (*z_frame)`／`p z_frame[0]`；不做 synthetic 具名 struct。
- **child 是静态 max 视图**：child 字段的 DWARF 类型来自 `CallSites.childSlotSummary()` 的 `ty`，即所有 `zcall` 候选中
  `abiSize` 最大的 frame 型，加上最严候选的 field align；它不随当前 active callee 或 pc 变化。
  没有运行时 tag 或按 pc 改写的 DWARF 变体；调试器要按已知 call site 自己重解释指针。
- `z_result`：有运行时返回位时，操作数是 `result_ptr.ref`，即 entry 的 optional payload＋
  `bitcast *UserRet`；没有运行时结果位时没有这条记录。对调试器调用或写结果不承诺，只是让隐藏
  指针可见。
- 三者都是 `DW_TAG_variable`（`arg = 0`），不是 formal parameter；hidden ABI 四参没有 formal
  debug home，第四参 `params` 也没有 record（它只指首驱暂时 tuple，resume 为 null）。
- **冲突与组后缀**：以本 pass 实际发射的 source 记录（`dbg_param_ptr`、`dbg_var_ptr`、
  `dbg_var_val`；不含被丢弃记录与 `dbg_arg_inline`）为集合。对本函数实际发射的 hidden 子集
  （`z_task`／`z_frame` 必有，`z_result` 仅在存在运行时返回位时参与）从空后缀开始检查；只要
  任一名被占用，就给**整个子集**同时加 `_`，直到组内全部空闲。用户有 `var z_task` 时，hidden
  变成 `z_task_`／`z_frame_`／`z_result_`，用户自己的 `z_task` 保留原名；不产生半后缀组合。
  没有 `result` 的 zfn 不因用户的 `z_result` 触发后缀，因为 hidden 记录不存在。
- **类型识别不靠名字**：`z_task` 的 debug 类型由 hidden task 的 ABI 参数位置识别。fixed 名或
  suffix 名都不能作为判别条件；否则 `p *z_task_` 会退回 `*anyopaque`。
- **为什么只有 task 需要类型重解释**：`z_frame` 的 `frame_ptr_inst` 和 `z_result` 的
  `result_ptr.ref` 是 entry 为运行时访问生成的 typed 指针；`z_task` 的原始 `.arg` 没有通用的
  typed 投影。zcall cancel guard、yield 的 state access 上的 `bitcast *Task` 是路径局部值，
  不保证在 entry 存在，也不支配 prologue 的记录。backend 只改 DWARF 类型，不补 AIR bitcast。

## 4. 流水线与代码落点

| 位置 | 作用 |
|---|---|
| `src/Air.zig` | `dbg_param_ptr` tag；`typeOfIndex`／`mustLower` 分组 |
| `src/z_lowering/InstSchema.zig` | `dbg_param_ptr` 的 `.pl_op` 行 |
| `src/z_lowering/TagSets.zig` | `count`；`debug_record`／`emitted_debug_record`／`emits_nothing`／`reads_nothing`／`non_register`；镜像表与 comptime 审计 |
| `src/z_lowering/Emitter.zig` | 保留 `dbg_var_ptr`／`dbg_var_val`／`dbg_param_ptr`；`dbg_arg_inline` 丢；被 `debug_dropped` 挡住的记录跳过 |
| `src/z_lowering/BodyPrologue.zig` | `emitDebugInfo`：`frame` 参数记录、`const` home 选择、hidden 具名组 `z_task`／`z_frame`／`z_result`、组后缀、`debug-drop`；`emitParamDebugRecords`：`stack` 参数在每个非 absorbed 组的首驱 `dbg_var_val` 值记录（锚点/load 来自 `rewriteStackParamReaders`） |
| `src/z_lowering/Session.zig` | `serveZeroWidthReads` 之后、`Emitter` 之前调用 `emitDebugInfo`；`mod.strip` 时不调用 |
| `src/z_lowering/BodyPrologue.zig` | `param_frame_field_ptr`（只复用已有指针）、`param_stack_load_sites`（每组 anchor/load 对）、`spill_slot_ptr`（prologue 局部）；`emitDebugInfo` 读这些 home 并写 `debug_dropped`（`FlatBody`） |
| `src/codegen/llvm.zig` | `airDbgParamPtr` 的源码序 `arg_no`；`airDbgVarVal` 的 zfn `dbg.value` 路径；源码 `DISubroutineType`（跳过 comptime）；按 ABI 位置识别 task 类型；`dbg_param_ptr` 分派 |
| `work/gates/check-tag-placement.py` | debug 臂与镜像 |
| `work/gates/check-zfn-debug-info.py` | 三种正例与两种 strip 负例；`frame` formal 的序言 home、`stack` 参数首驱值记录的位置、名字、组后缀、Task 类型 |
| `docs/maintenance.md` §2 | 改调试记录的维护规则 |
| `work/README.md`、`docs/port-checklist.md` | 门/探针入口同步 |
| `tests/zfn-debug-vars.zig`、`tests/zfn-debug-shadow.zig` | stack/frame 参数、`var`、`const`、hidden、冲突与运行时断言 |

相位顺序的理由：`rewriteStorage` 先把参数/alloc 的 use 改到稳定地址；`emitSpills` 决定 spill slot；
容器/call/yield 的读回可能在 body 里铺 load，调试记录不参与，但 home 选择要知道它们已经存在；
`emitDebugInfo` 最后跑，所有 storage 已定型。它只改写记录和追加 prologue 记录，不再改放置。

## 5. 正确性不变量

- **home 已发射且支配**：每条被发射的记录，其操作数在记录位置已定义并支配记录。
- **值 home 同段**：`dbg.value` 的值与记录之间没有挂起点；跨挂起时用 slot 声明或丢弃。
- **栈地址不跨段**：`dbg_var_ptr` 命名栈 alloca 时，记录与 alloca 同段；跨段时该 local 应已
  提升为帧槽，操作数会是指针。
- **不做悬空引用**：记录不命名用户参数 `.arg`、`ret_ptr`、被 forward 的 load、容器结果或被
  丢弃的 def；home 规则与 `debug_dropped` 实现这条不变量。
- **无放置副作用**：不改 `Storage`／`SpillAnalysis`／`SlotLoads` 的读者集合，不改帧 slot 数、
  load 条数或放置事件计数；不新增栈 alloca、帧 slot 或存储。AIR 里新增的只有调试记录；帧槽记录
  提升到 prologue 时复用同一条 AIR 记录。
- **strip 不变**：`mod.strip` 构建不生成记录、不追加新 tag/指针；AIR、LLVM IR、机器码与加这套
  信息之前一致。非 strip 构建只多 `.debug_*` 与 debug intrinsic，`.text`／帧字节不变。
- **模式**：只由 `mod.strip` 决定；Debug／ReleaseSafe／ReleaseFast 生成记录，ReleaseSmall 默认
  与 `-fstrip` 不生成。`Config.resolve` 的 `root_strip` 沿用上游；不新增 strip 开关。
- **hidden ABI**：hidden 四参没有 formal parameter debug 变量；`z_task`／`z_frame`／`z_result`
  是具名 local，是刻意的暴露，不是 ABI 参数。
- **stack 参数**：只有首驱 reader 锚点产出的值记录，resume 之后不声称可读；不对 tuple 建持久
  formal home（resume 时 `params` 为 null），也不新增 alloca／slot 来延长生命周期。

## 6. 边界

- **cleanup body**：`zcall` 的 cancel cleanup 是 defer body 的独立 body，仅在 cancel arm 执行。
  `BodyPrologue.dropCleanupRecord` 丢弃归属于 cleanup body 的所有 `dbg_var_ptr`／`dbg_var_val`，
  计 `cleanup-clone`。因此 cleanup 内声明的变量、cleanup 里的内联参数没有记录；主函数 normal
  body 的记录仍在，外层变量不因这条规则被删除。cleanup body 是 z-dialect 结构，不是普通函数
  行为；支持它需要独立 lexical scope 与重名处理，暂不做。
- **内联参数**：`dbg_inline_block`／`dbg_arg_inline` 是 Sema 展开普通 `inline fn`（或
  `always_inline` 调用）时产生的记录，不是 zfn 自身被 Sema inline；zfn 不能声明为 inline
  （`tests-reject/rej-zfn-inline.zig`），LLVM 后续内联也不产生 AIR 记录。zfn 调用 inline helper
  时，helper 的 body 会以 `dbg_inline_block` 进入 zfn AIR（见
  `tests/inline-helper-resume-in-zfn.zig`）。扁平 emitter 发射该 block 的子 body，但不发射
  `dbg_inline_block` 本身，backend 不会打开内联 scope；此时给内联参数编号会伪造外层函数的
  formal parameter，所以 `dbg_arg_inline` 仍丢。普通函数不走这条扁平 emitter，仍由 upstream
  backend 处理内联参数；要支持 zfn 内联参数，需保留 inline scope，属另一套作用域机制。
- **词法作用域**：lowering 扁平化 `block`／`loop`／arm；记录挂在 `DW_TAG_subprogram` 上，
  `info locals` 在整个函数列出，不保证 block 级生命周期。
- **挂起任务**：不承诺 `bt` 显示 parked task，也不建 task 注册表；挂起态至多靠 `z_task` 指针和
  帧偏移手工读。
- **未使用 task**：记录仍生成，但 LLVM 可能不给未使用实参 location；`p z_task` 可能失败。写
  `@task()` 后正常；不新增 slot 或真实 use 去伪造。
- **`z_frame` 可见性**：typed frame 指针是 entry 材料，但 LLVM 仍可能在某些 PC 上把它报成
  optimized out；`p z_frame`／`p (*z_frame)` 按当前 shape 尽力，不作为每个断点的保证。
- **stack 参数调试可见性**：首驱挂起前可读；resume 后不在 location range 内，gdb 报
  unavailable／optimized-out。tuple 只在首驱栈上存活，不能为 resume 伪造第二驱位置。
- **synthetic frame 类型**：不做具名 `pc`／`params`／`locals`／`child` struct；当前按 slot 位置读。
- **debug-only materialization**：不为“只被调试记录使用、没有 home”的变量新增 slot、load 或
  alloca；需要时另立事项并先证明代码布局不变。

## 7. 验证与验收

- **IR 门**：`work/gates/check-zfn-debug-info.py` 在 `tests/zfn-debug-vars.zig`、
  `tests/basic-params-yield.zig`、`tests/zfn-debug-shadow.zig` 上，Debug／ReleaseSafe／
  ReleaseFast 三档正例检查：
  - `frame` 参数是 `arg: N` formal parameter（`arg` 按源码形参序），`stack` 参数是 `arg: 0`
    local 值记录、只在首驱段、不在 `Entry`；`var`／`const` 是 `arg: 0` local；
  - `frame` 参数用 `dbg.value`＋`DW_OP_deref`，`stack` 参数与纯值、hidden 用 `dbg.value`，
    帧槽/栈 alloca home 用 `dbg.declare`；
  - hidden 组名共享后缀，`z_task` 有真实 `Task` 类型，hidden 四参没有 formal record；
  - 无 reader 参数无记录；内联参数不出现；同模块普通函数保留参数记录。
  `-fstrip` 与 ReleaseSmall 两档负例检查 zfn body 没有 debug intrinsic、record 或
  `dbg_param_ptr`。模式集合只由 `mod.strip` 决定。
- **gdb 探针**：`work/probe-zfn-debug.sh`（按需，gdb 缺失时 skip）在 yield 前后核对
  `info args`／`info locals`／`p`、`p *z_task`、调用链与普通函数对照；`stack` 参数在 yield 前
  可读，resume 后为 unavailable，`frame` 对照参数在 yield 前后均可读。gdb 输出格式因版本而异，
  探针只钉名字与值；IR 门是权威。
- **strip 对照**：同一 case 用 `-fstrip -fno-error-tracing` 与 `-fno-strip -fno-error-tracing`
  比较 `.text`／`.eh_frame`，debug 不改变代码布局；用改前/改后编译器各编一次 `-fstrip` 与
  `-OReleaseSmall`，比较 pre-opt LLVM IR 与整个二进制，必须逐字节相同。读数在
  `docs/perf-baseline.md`，不改基线。`stack` 参数的首驱值记录不新增存储或 load；若某项要求
  为 resume 造 alloca 或迁移 slot，按 §2 的取舍顺序丢弃该记录并计 `debug-drop`。
- **全套件**：`./work/build.sh`；`run-tests`、`run-reject`、`run-unit`、`gates.sh`、`sweep.sh`、
  `run-shape.sh`；`zig fmt --check`；`work-tree`。放置门
  （`param-load`、`register-value-load`、`call-result-load`、`resume-value-load`、
  `block-param-load`、`alloc-load`）读数不变；若变，先查哪条记录被当成 reader，不改门期望。
  当前水线在 `docs/open-issues.md` §2。
